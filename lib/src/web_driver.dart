// Browser delivery uses the current origin and never navigates to a feed URL.
// ignore_for_file: avoid_web_libraries_in_flutter
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:http/http.dart' as http;
import 'package:pub_semver/pub_semver.dart';
import 'package:web/web.dart' as web;

import 'platform_contract.dart';

// Flutter usually writes build_number separately. Some deployments use
// semantic build metadata instead. Compare only exact numeric identifiers.
const _maxExact = 9007199254740991;

int? _buildNumber(Object? raw) {
  if (raw == null || raw == '') return null;
  if (raw is int && raw >= 0 && raw <= _maxExact) return raw;
  if (raw is String && RegExp(r'^[0-9]{1,16}$').hasMatch(raw)) {
    final number = int.tryParse(raw);
    if (number != null && number <= _maxExact) return number;
  }
  throw const FormatException('Invalid web build number');
}

Version _deploymentVersion(Object? raw) {
  if (raw is! String || raw.length > 256) {
    throw const FormatException('Expected a deployment version');
  }
  try {
    final parsed = Version.parse(raw);
    if ([
      parsed.major,
      parsed.minor,
      parsed.patch,
      ...parsed.preRelease.whereType<int>(),
      ...parsed.build.whereType<int>(),
    ].any((part) => part > _maxExact)) {
      throw const FormatException();
    }
    return parsed;
  } on FormatException {
    throw const FormatException('Invalid deployment version');
  }
}

int? _numericBuild(Version version) {
  if (version.build.length != 1 || version.build.first is! int) return null;
  return _buildNumber(version.build.first);
}

/// Reads Flutter version metadata relative to the HTML base element.
class BrowserUpdatePlugin extends PlatformDriver implements CheckCooldown {
  /// Installed semantic version, optionally with a numeric build.
  final String version;
  final http.Client _client;
  late final _metadata = MetadataReader(_client);
  bool _disposed = false;

  /// Deployment root in the current origin.
  final Uri base;

  /// Host action invoked after approval to reload.
  final void Function() reload;
  static Uri? _registered;

  /// Captures the Flutter deployment base for browser checks.
  static void registerWith(Registrar registrar) {
    _registered = Uri.parse(web.document.baseURI);
  }

  /// Creates an adapter with an injectable reload action and HTTP client.
  BrowserUpdatePlugin(this.version, this.base, this.reload, this._client);
  @override
  Duration get checkCooldown => _metadata.checkCooldown;

  @override
  Future<PlatformOffer?> check() async {
    if (base.origin != Uri.base.origin) {
      throw StateError('Expected a same-origin deployment');
    }
    final uri = base
        .resolve('version.json')
        .replace(
          queryParameters: {
            'check': DateTime.now().microsecondsSinceEpoch.toString(),
          },
        );
    final data = await _metadata.read(uri);
    final next = _deploymentVersion(data['version']);
    final current = _deploymentVersion(version);
    final embedded = _numericBuild(next);
    final separate = _buildNumber(data['build_number']);
    if (embedded != null && separate != null && embedded != separate) {
      throw const FormatException('Conflicting web build numbers');
    }
    final build = separate ?? embedded;
    final installed = _numericBuild(current);
    final a = Version(
      next.major,
      next.minor,
      next.patch,
      pre: next.preRelease.isEmpty ? null : next.preRelease.join('.'),
    );
    final b = Version(
      current.major,
      current.minor,
      current.patch,
      pre: current.preRelease.isEmpty ? null : current.preRelease.join('.'),
    );
    if (a < b ||
        (a == b &&
            (installed == null || build == null || build <= installed))) {
      return null;
    }
    return PlatformOffer(build == null ? next.toString() : '$a+$build');
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    final latest = await check();
    if (_disposed || latest?.version != offer.version) {
      throw StateError('Web deployment changed, check again');
    }
    reload();
    return true;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _metadata.dispose();
    _client.close();
  }
}

/// Creates a same-origin browser updater.
PlatformDriver createDriver(
  String version,
  String country,
  DesktopFeed? desktop,
) => BrowserUpdatePlugin(
  version,
  BrowserUpdatePlugin._registered ?? Uri.parse(web.document.baseURI),
  () => web.window.location.reload(),
  http.Client(),
);
