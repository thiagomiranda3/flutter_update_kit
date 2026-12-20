/// Optional Windows appcast migration. The host supplies its existing
/// WinSparkle binding and XML parser. No DLL is loaded by importing this file.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'platform_updates.dart';
import 'src/response_body.dart';

/// An adapter for an existing signed appcast. The preview is advisory. Only
/// the native updater may verify the download and present install consent.
/// Keep one instance on the main isolate for the lifetime of the application.
/// Never use the native unattended installation command with this driver.
final class WinSparkleDriver extends PlatformDriver {
  static WinSparkleDriver? _owner;

  /// Fixed public HTTPS appcast. Select channels through host-owned URLs.
  final Uri appcast;

  /// Select an eligible version from untrusted XML, or null when current.
  /// The host parser must reject malformed feeds and unsigned enclosures.
  final String? Function(String xml) previewVersion;

  /// Verify native automatic checks are disabled before each request.
  final bool Function() manualMode;

  /// Open WinSparkle's interactive review for the configured feed. Resolve
  /// true on native handoff, false on cancellation, and throw on failure.
  /// WinSparkle must have a trusted public key pinned by the installed host.
  final Future<bool> Function(Uri appcast) review;

  /// Deadline for each appcast preview, excluding time spent in native UI.
  final Duration timeout;
  final http.Client _client;
  final bool _owned;
  PlatformOffer? _offer;
  String? _preview;
  bool _closed = false;
  bool _reviewing = false;
  Completer<void>? _abort;

  /// Own the process-wide WinSparkle session in one Flutter isolate.
  /// A supplied test [client] is borrowed. The default client sends no
  /// credentials and rejects redirects. Checks never start native UI.
  WinSparkleDriver({
    required this.appcast,
    required this.previewVersion,
    required this.manualMode,
    required this.review,
    this.timeout = const Duration(seconds: 15),
    http.Client? client,
  }) : _owned = client == null,
       _client = client ?? http.Client() {
    try {
      if (appcast.scheme != 'https' ||
          appcast.host.isEmpty ||
          appcast.userInfo.isNotEmpty ||
          appcast.hasQuery ||
          appcast.hasFragment ||
          timeout <= Duration.zero) {
        throw ArgumentError(
          'Expected a direct public HTTPS appcast and a positive timeout',
        );
      }
      if (_owner != null) throw StateError('WinSparkle is already in use');
      _owner = this;
    } catch (_) {
      if (_owned) _client.close();
      rethrow;
    }
  }

  void _ready() {
    if (_closed || _abort != null || _reviewing || !manualMode()) {
      throw StateError(
        'Expected one idle, manually controlled WinSparkle session',
      );
    }
  }

  Future<String> _read() async {
    _ready();
    final stop = _abort = Completer<void>();
    try {
      return await Future.any([
        _fetch(stop),
        stop.future.then<String>(
          (_) => throw StateError('Appcast check stopped'),
        ),
      ]).timeout(timeout);
    } finally {
      if (!stop.isCompleted) stop.complete();
      _abort = null;
    }
  }

  Future<String> _fetch(Completer<void> stop) async {
    final request = http.AbortableRequest(
      'GET',
      appcast,
      abortTrigger: stop.future,
    )..followRedirects = false;
    final response = await _client.send(request);
    const limit = 256 * 1024;
    if (stop.isCompleted ||
        response.statusCode != 200 ||
        (response.contentLength ?? 0) > limit) {
      discardBody(response);
      throw const FormatException('Expected a bounded direct appcast');
    }
    final bytes = BytesBuilder();
    await consumeBody(response.stream, appcast, stop, (chunk) {
      if (bytes.length + chunk.length > limit) {
        throw const FormatException('Appcast too large');
      }
      bytes.add(chunk);
    });
    final xml = utf8.decode(bytes.takeBytes());
    if (xml.contains('<!DOCTYPE') || xml.contains('<!ENTITY')) {
      throw const FormatException('Appcast declarations are unsupported');
    }
    return xml;
  }

  @override
  Future<PlatformOffer?> check() async {
    _offer = null;
    _preview = null;
    final xml = await _read();
    final version = previewVersion(xml);
    if (version == null) return null;
    if (version.isEmpty ||
        version.length > 128 ||
        !RegExp(r'^[A-Za-z0-9.+_-]+$').hasMatch(version)) {
      throw const FormatException('Invalid release label');
    }
    _ready();
    _preview = xml;
    return _offer = PlatformOffer(version);
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    if (immediate || !identical(offer, _offer)) {
      throw StateError('Expected the reviewed offer');
    }
    final xml = await _read();
    _ready();
    if (xml != _preview || !identical(offer, _offer)) {
      _offer = null;
      _preview = null;
      throw StateError('Appcast changed during approval');
    }
    _reviewing = true;
    try {
      final accepted = await review(appcast);
      if (accepted) _offer = null;
      return accepted;
    } finally {
      _reviewing = false;
      if (_closed) _owner = null;
    }
  }

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    _offer = null;
    _preview = null;
    _abort?.complete();
    if (_owned) _client.close();
    // A native dialog can outlive a Flutter widget. Never permit a second
    // owner to start another native review before the first one settles.
    if (!_reviewing) _owner = null;
  }
}
