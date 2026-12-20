// Local checks only. Process commands are fixed and receive paths as data.
// Native trust complements the signed release and cannot authorize a feed.
/// Platform-specific free space and distribution signature checks.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'src/space.dart';

export 'src/linux_package.dart' show LinuxPackageIdentity, linuxPackageIdentity;
export 'src/msix_package.dart' show MsixPackageIdentity, msixPackageIdentity;

Future<ProcessResult> _windows(String command, String path) {
  final system = Platform.environment['SystemRoot'];
  if (system == null) throw UnsupportedError('Windows system root unavailable');
  final shell = p.join(system, 'System32', 'WindowsPowerShell', 'v1.0');
  return Process.run(
    p.join(shell, 'powershell.exe'),
    [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      // A PowerShell 7 parent can supply incompatible modules. Resolve
      // signature commands only from the native system shell's modules.
      r"$env:PSModulePath=[IO.Path]::Combine($PSHOME,'Modules'); " + command,
    ],
    environment: {'KIT_CHECK_PATH': p.normalize(path)},
  );
}

/// Queries available space at the resolved destination directory.
Future<int> availableBytes(Directory directory) async {
  final path = await directory.resolveSymbolicLinks();
  if (Platform.isWindows) {
    final result = await _windows(
      r'([IO.DriveInfo]::new([IO.Path]::GetPathRoot($env:KIT_CHECK_PATH))).AvailableFreeSpace',
      path,
    );
    if (result.exitCode == 0) return int.parse(result.stdout.toString().trim());
  } else if (Platform.isLinux || Platform.isMacOS) {
    final result = await Process.run(
      '/bin/df',
      ['-Pk', path],
      environment: {'LC_ALL': 'C'},
    );
    if (result.exitCode == 0) {
      final text = result.stdout.toString().trim().split('\n').last;
      final match = RegExp(r'\s(\d+)\s+\d+%\s').firstMatch(text);
      if (match != null) return int.parse(match[1]!) * 1024;
    }
  }
  throw const FileSystemException('Could not determine free space');
}

/// Checks bundle integrity and local Gatekeeper assessment.
Future<bool> macDistributionTrust(Directory bundle) async {
  if (!Platform.isMacOS) throw UnsupportedError('Requires macOS');
  final path = bundle.absolute.path;
  for (final invocation in [
    ['/usr/bin/codesign', '--verify', '--deep', '--strict', path],
    ['/usr/sbin/spctl', '--assess', '--type', 'execute', path],
  ]) {
    final check = await Process.run(
      invocation.first,
      invocation.skip(1).toList(),
    );
    if (check.exitCode != 0) return false;
  }
  return true;
}

/// Checks Authenticode status against the configured certificate thumbprint.
Future<bool> windowsDistributionTrust(
  File executable,
  String thumbprint,
) async {
  if (!Platform.isWindows) throw UnsupportedError('Requires Windows');
  if (!RegExp(r'^[A-Fa-f0-9]{40}$').hasMatch(thumbprint)) {
    throw const FormatException('Invalid pinned certificate thumbprint');
  }
  // Use a single command with explicit statement boundaries. The path is
  // always data. Accept exactly one valid result with a matching certificate.
  final result = await _windows(
    r"$ErrorActionPreference='Stop'; "
    r'$s=Get-AuthenticodeSignature -LiteralPath $env:KIT_CHECK_PATH; '
    r"if ($s.Status -ne 'Valid' -or $null -eq $s.SignerCertificate) { exit 1 }; "
    r'[Console]::Out.Write($s.SignerCertificate.Thumbprint)',
    executable.absolute.path,
  );
  return result.exitCode == 0 &&
      result.stdout.toString().trim().toUpperCase() == thumbprint.toUpperCase();
}

/// Strict package policy for the host's actual installation volume.
///
/// Pass [verify] as the desktop feed's verifyPackage callback. The host owns
/// the destination and the estimate of installed bytes, including temporary
/// files. The normal download and AppImage backup budgets still apply.
final class InstallerPreflight {
  /// Existing directory on the volume used by the native installer.
  final Directory destination;

  /// Host estimate of the minimum working space for unpacking and setup.
  final int requiredBytes;

  /// Free space to leave available after the installation.
  final int reserveBytes;

  /// Authenticate the OS signature and expected publisher for this package.
  final Future<bool> Function(File file, String version) trust;

  /// Free space query. Defaults to the platform implementation.
  final Future<int> Function(Directory directory) freeBytes;

  /// Configure the target independently of downloaded metadata.
  InstallerPreflight({
    required this.destination,
    required this.requiredBytes,
    required this.trust,
    this.reserveBytes = 0,
    this.freeBytes = availableBytes,
  }) {
    if (!p.isAbsolute(destination.path) ||
        requiredBytes <= 0 ||
        reserveBytes < 0) {
      throw ArgumentError(
        'Expected an absolute installation path and valid space budget',
      );
    }
  }

  /// Check the package and destination after staging, before native handoff.
  /// Returning false vetoes the handoff. A shortage throws UpdateSpaceException.
  Future<bool> verify(String path, String version) async {
    if (!p.isAbsolute(path) ||
        await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.file ||
        !await trust(File(path), version)) {
      return false;
    }
    if (await FileSystemEntity.type(destination.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return false;
    }
    final volume = Directory(await destination.resolveSymbolicLinks());
    requireUpdateSpace(
      UpdateSpacePhase.install,
      requiredBytes: requiredBytes,
      availableBytes: await freeBytes(volume),
      reserveBytes: reserveBytes,
    );
    return p.equals(volume.path, await destination.resolveSymbolicLinks());
  }
}
