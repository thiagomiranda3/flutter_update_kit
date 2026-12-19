// Browser delivery uses the current origin and never navigates to a feed URL.
// ignore_for_file: avoid_web_libraries_in_flutter
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:http/http.dart' as http;
import 'package:pub_semver/pub_semver.dart';
import 'package:web/web.dart' as web;

import 'platform_contract.dart';

/// Reads Flutter version metadata relative to the HTML base element.
class BrowserUpdatePlugin extends PlatformDriver {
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
    final next = Version.parse(data['version'] as String);
    final current = Version.parse(version);
    final build = int.tryParse('${data['build_number']}') ?? 0;
    final installed = int.tryParse(current.build.join('.'));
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
    if (a < b || (a == b && (installed == null || build <= installed))) {
      return null;
    }
    return PlatformOffer(build > 0 ? '$a+$build' : '$a');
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
