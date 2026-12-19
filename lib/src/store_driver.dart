// The stores own executable delivery. This adapter never loads remote code.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

import 'platform_contract.dart';

/// Store adapter for Android Play or iOS App Store distribution.
class StoreDriver extends PlatformDriver
    with WidgetsBindingObserver
    implements CheckCooldown {
  /// Channel implemented by the Android and iOS plugins.
  static const channel = MethodChannel('flutter_update_kit/store');

  /// True on Google Play installations.
  final bool android;

  /// Two-letter storefront code used for Apple lookup.
  final String country;

  /// Client for product metadata requests.
  final http.Client client;
  final bool _owns;
  late final _metadata = MetadataReader(client);
  bool _disposed = false;
  int? _id;
  static int _request = 0;
  int? _opening;
  bool _applying = false;
  bool _interrupted = false;
  final _events = StreamController<StoreProgress>.broadcast();
  static StoreDriver? _owner;

  /// Connects a single Play progress listener or a storefront lookup client.
  StoreDriver(this.android, this.country, {http.Client? httpClient})
    : client = httpClient ?? http.Client(),
      _owns = httpClient == null {
    if (!android && !RegExp(r'^[a-zA-Z]{2}$').hasMatch(country)) {
      throw ArgumentError.value(country, 'country');
    }
    if (android) {
      if (_owner != null) {
        throw StateError('Dispose the previous Play session first');
      }
      _owner = this;
      channel.setMethodCallHandler((call) async {
        if (call.method != 'progress') throw MissingPluginException();
        final args = call.arguments as Map;
        if (!_events.isClosed) {
          _events.add((
            phase: args['phase'] as String,
            bytes: args['bytes'] as int,
            total: args['total'] as int,
            error: args['error'] as int,
          ));
        }
      });
    }
  }
  @override
  Stream<StoreProgress> get progress => _events.stream;

  @override
  Duration get checkCooldown =>
      android ? Duration.zero : _metadata.checkCooldown;

  @override
  Future<PlatformOffer?> check() async {
    if (_disposed) throw StateError('Store session closed');
    if (android) {
      final info = await channel.invokeMapMethod<String, dynamic>('check');
      if (info == null) return null;
      final flexible = info['flexible'] == true;
      final immediate = info['immediate'] == true;
      final resume = info['resume'] == true;
      final phase = info['phase'] as String;
      // Availability alone cannot justify a blocking prompt. Play may
      // allow neither start mode while still owning a prior transfer.
      if (!resume &&
          !flexible &&
          !immediate &&
          phase != 'downloading' &&
          phase != 'installing' &&
          phase != 'ready') {
        return null;
      }
      return PlatformOffer(
        info['version'] as String,
        flexible: flexible,
        immediate: immediate,
        resume: resume,
        priority: info['priority'] as int,
        stalenessDays: info['stalenessDays'] as int?,
        downloadedBytes: info['bytes'] as int? ?? 0,
        totalBytes: info['total'] as int? ?? 0,
        phase: phase,
      );
    }
    _id = null;
    final local = await channel.invokeMapMethod<String, String>('identity');
    if (_applying && _interrupted) return null;
    if (local == null ||
        (local['bundle'] ?? '').isEmpty ||
        (local['version'] ?? '').isEmpty) {
      throw StateError('Missing iOS identity');
    }
    final installed = marketingVersion(local['version']!);
    final url = Uri.https('itunes.apple.com', '/lookup', {
      'bundleId': local['bundle']!,
      'entity': 'software',
      'country': country.toLowerCase(),
    });
    final data = await _metadata.read(url);
    final results = data['results'];
    if (results is! List || results.any((item) => item is! Map)) {
      throw const FormatException('Invalid App Store results');
    }
    final records = results.cast<Map>().where(
      (e) => e['bundleId'] == local['bundle'] && e['kind'] == 'software',
    );
    if (records.isEmpty) {
      throw StateError('App not found in the selected storefront');
    }
    if (records.length != 1) {
      throw const FormatException('Ambiguous App Store listing');
    }
    final item = records.single;
    final version = item['version'];
    final id = item['trackId'];
    final notes = item['releaseNotes'] ?? '';
    if (version is! String || id is! int || id <= 0 || notes is! String) {
      throw const FormatException('Invalid App Store product');
    }
    final proposed = marketingVersion(version);
    final minimum = item['minimumOsVersion'];
    if (minimum != null) {
      if (minimum is! String) {
        throw const FormatException('Invalid minimum iOS version');
      }
      final required = marketingVersion(minimum);
      // Previous native plugins only reported bundle and marketing version.
      final system = local['systemVersion'];
      if (system != null && marketingVersion(system) < required) return null;
    }
    if (proposed <= installed) return null;
    _id = id;
    return PlatformOffer(version, notes: notes);
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    if (_disposed || _applying) {
      throw StateError('Store session closed or busy');
    }
    final binding = WidgetsBinding.instance;
    final state = binding.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) return false;
    _interrupted = false;
    _applying = true;
    binding.addObserver(this);
    try {
      return await _applyInForeground(offer, immediate);
    } on http.RequestAbortedException {
      if (!_interrupted) rethrow;
      return false;
    } finally {
      binding.removeObserver(this);
      _applying = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _interrupt();
  }

  // A pause followed by a quick resume still invalidates the old approval.
  // Native code ignores cancellation once the store has taken control.
  void _interrupt() {
    if (!_applying || _interrupted) return;
    _interrupted = true;
    _metadata.cancelPending();
    final request = _opening;
    if (request != null) {
      channel.invokeMethod<void>('cancelOpen', {'request': request}).ignore();
    }
  }

  Future<bool> _applyInForeground(PlatformOffer offer, bool immediate) async {
    if (!android) {
      final id = _id;
      if (id == null) throw StateError('Check the App Store first');
      final latest = await check();
      if (_interrupted) {
        _id = null;
        return false;
      }
      if (_disposed ||
          _id != id ||
          latest?.version != offer.version ||
          latest?.notes != offer.notes) {
        _id = null;
        throw StateError('App Store listing changed, check again');
      }
      return _dispatch('open', {'id': id});
    }
    if (offer.phase == 'installing' ||
        (offer.phase == 'downloading' && !offer.resume)) {
      throw StateError('Play is already applying this update');
    }
    if (offer.phase == 'ready') {
      return _dispatch('complete', {'version': offer.version});
    }
    final fullScreen = offer.resume || immediate || !offer.flexible;
    if (!offer.resume && fullScreen && !offer.immediate) {
      throw StateError('Play did not allow the requested update mode');
    }
    return _dispatch('start', {
      'version': offer.version,
      'immediate': fullScreen,
      'resume': offer.resume,
    });
  }

  Future<bool> _dispatch(String method, Map<String, Object> args) async {
    if (_disposed || _opening != null) {
      throw StateError('Store session closed or busy');
    }
    final request = _opening = ++_request;
    try {
      return await channel.invokeMethod<bool>(method, {
            ...args,
            'request': request,
          }) ??
          false;
    } finally {
      _opening = null;
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _interrupt();
    if (_applying) WidgetsBinding.instance.removeObserver(this);
    _metadata.dispose();
    if (_owner == this) {
      channel.setMethodCallHandler(null);
      _owner = null;
    }
    unawaited(_events.close());
    if (_owns) client.close();
  }
}
