// Native dispatch for the common Flutter interface.
import 'dart:io';

import 'package:path/path.dart' as p;

import '../flutter_update_kit.dart';
import '../preflight.dart';
import 'installer_driver.dart';
import 'platform_contract.dart';
import 'release_version.dart';
import 'sparkle_driver.dart';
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
  if (Platform.isMacOS) return SparkleDriver();
  final platform = DesktopUpdatePlugin._platform ?? Platform.operatingSystem;
  if ((platform == 'linux' || platform == 'windows') &&
      desktop != null &&
      desktop.target.startsWith('$platform-')) {
    return createInstallerDriver(version, desktop);
  }
  throw UnsupportedError('Configure a matching signed feed for $platform');
}

/// Builds the signed installer adapter after native platform selection.
InstallerDriver createInstallerDriver(String version, DesktopFeed config) {
  final github = config is GitHubDesktopFeed ? config.source : null;
  final path = config.previousInstaller;
  if (path != null && !p.isAbsolute(path)) {
    throw ArgumentError('Expected an absolute previous installer path');
  }
  if (config.zstdPath case final executable?) {
    if (!p.isAbsolute(executable)) {
      throw ArgumentError('Expected an absolute Zstandard path');
    }
  }
  if (config.windowsInstaller != WindowsInstaller.interactive &&
      !config.target.startsWith('windows-')) {
    throw ArgumentError('Windows installer profiles require a Windows target');
  }
  if (config.windowsThumbprint case final thumbprint?) {
    if (!config.target.startsWith('windows-') ||
        !RegExp(r'^[A-Fa-f0-9]{40}$').hasMatch(thumbprint)) {
      throw ArgumentError('Expected a Windows Authenticode thumbprint');
    }
  }
  return InstallerDriver(
    AutoUpdater(
      UpdateKit(
        app: config.app,
        channel: config.channel,
        target: config.target,
        current: releaseVersion(version),
        abi: 'installer-only',
        storage: Directory(config.directory),
        exclusiveStorage: config.exclusiveStorage,
        sharedChunkStorage: config.sharedChunkStorage == null
            ? null
            : Directory(config.sharedChunkStorage!),
        publicKey: config.publicKey,
        minimumSequence: config.minimumSequence,
        additionalPublicKeys: config.additionalPublicKeys,
        revokedPublicKeys: config.revokedPublicKeys,
        feed: github == null ? config.url : null,
        github: github,
        accessToken: config.accessToken,
        retries: config.retries,
        parallelism: config.parallelism,
        timeout: config.timeout,
        cacheBytes: config.cacheBytes,
        reusePreviousInstaller: config.reusePreviousInstaller,
        zstdPath: config.zstdPath,
        mirrors: config.mirrors,
        presign: config.presign,
        freeBytes: availableBytes,
        reserveBytes: config.reserveBytes,
        recheckInstallers: config.recheckInstallers,
        verifyPackage: config.verifyPackage,
        installerTrust: (file) async {
          final thumbprint = config.windowsThumbprint;
          if (thumbprint != null &&
              !await windowsDistributionTrust(file, thumbprint)) {
            return false;
          }
          return await config.verifyInstaller?.call(file.absolute.path) ?? true;
        },
      ),
      windowsInstaller: config.windowsInstaller,
      prepareToQuit: config.prepareToQuit,
      quit: config.quit,
      autoDownload: false,
    ),
    reuseFrom: path == null ? null : File(path),
    previewDownload: config.previewDownload,
    confirmLargerDownload: config.confirmLargerDownload,
  );
}
