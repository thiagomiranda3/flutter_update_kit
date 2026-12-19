// Native dispatch for the common Flutter interface.
import 'dart:async';
import 'dart:io';

import '../flutter_update_kit.dart';
import '../macos.dart';
import '../preflight.dart';
import 'platform_contract.dart';
import 'store_driver.dart';

/// Registers the Dart-only Windows and Linux installer backend.
abstract final class DesktopUpdatePlugin {
  static String? _platform;

  /// Called by Flutter's generated plugin registrant.
  static void registerWith() {
    _platform = Platform.operatingSystem;
  }
}

/// Select a store or desktop adapter without importing browser APIs.
PlatformDriver createDriver(
  String version,
  String country,
  DesktopFeed? desktop,
) {
  if (Platform.isIOS || Platform.isAndroid) {
    return StoreDriver(Platform.isAndroid, country);
  }
  if (Platform.isMacOS) return _Sparkle();
  final platform = DesktopUpdatePlugin._platform ?? Platform.operatingSystem;
  if ((platform == 'linux' || platform == 'windows') &&
      desktop != null &&
      desktop.target.startsWith('$platform-')) {
    if (desktop.windowsThumbprint case final thumbprint?) {
      if (platform != 'windows' ||
          !RegExp(r'^[A-Fa-f0-9]{40}$').hasMatch(thumbprint)) {
        throw ArgumentError('Expected a Windows Authenticode thumbprint');
      }
    }
    return _Desktop(version, desktop);
  }
  throw UnsupportedError('Configure a matching signed feed for $platform');
}

class _Desktop extends PlatformDriver {
  final AutoUpdater updater;
  _Desktop(String version, DesktopFeed config)
    : updater = AutoUpdater(
        UpdateKit(
          app: config.app,
          channel: config.channel,
          target: config.target,
          current: version,
          abi: 'installer-only',
          storage: Directory(config.directory),
          publicKey: config.publicKey,
          feed: config.url,
          freeBytes: availableBytes,
          installerTrust: (file) async {
            final thumbprint = config.windowsThumbprint;
            if (thumbprint != null &&
                !await windowsDistributionTrust(file, thumbprint)) {
              return false;
            }
            return await config.verifyInstaller?.call(file.absolute.path) ??
                true;
          },
        ),
        prepareToQuit: config.prepareToQuit,
        quit: config.quit,
        autoDownload: false,
      );

  @override
  Future<PlatformOffer?> check() async {
    final value = await updater.checkForUpdates();
    if (value == null) return null;
    if (value.kind != UpdateKind.installer) {
      throw StateError('Expected an installer feed');
    }
    final r = value.release;
    return PlatformOffer(
      r.version,
      notes: r.notes,
      mandatory: r.requiredAt(DateTime.now()),
    );
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    if (updater.available?.release.version != offer.version) {
      throw StateError('Stale installer');
    }
    await updater.downloadUpdate();
    return updater.quitAndInstall();
  }

  @override
  void dispose() => updater.kit.dispose();
}

class _Sparkle extends PlatformDriver {
  @override
  Future<PlatformOffer?> check() async {
    final response = Completer<PlatformOffer?>();
    final sub = MacUpdates.events.listen((event) {
      if (response.isCompleted) return;
      switch (event['phase']) {
        case 'available':
          response.complete(PlatformOffer(event['version']!));
        case 'current':
          response.complete(null);
        case 'aborted':
          response.completeError(StateError('Sparkle check failed'));
      }
    });
    try {
      await MacUpdates.probe();
      return await response.future.timeout(const Duration(seconds: 30));
    } finally {
      await sub.cancel();
    }
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    await MacUpdates.check();
    return true;
  }
}
