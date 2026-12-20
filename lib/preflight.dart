// Local checks only. Process commands are fixed and receive paths as data.
// Native trust complements the signed release and cannot authorize a feed.
/// Platform-specific free space and distribution signature checks.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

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
