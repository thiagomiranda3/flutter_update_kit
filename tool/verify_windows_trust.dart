// CI probe for Authenticode pinning and untrusted MSIX staging.
// No executable is launched and no certificate or package is installed.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/preflight.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Future<void> main(List<String> args) async {
  if (!Platform.isWindows || args.length != 6) {
    throw ArgumentError(
      'Expected trusted EXE, certificate thumbprint and MSIX fixtures',
    );
  }
  final trusted = File(args[0]);
  final pin = args[1];
  if (!await trusted.exists()) throw StateError('Missing SDK tool');
  final destination = File(args[2]).absolute.parent;
  Future<bool> check(String thumbprint, int size) => InstallerPreflight(
    destination: destination,
    requiredBytes: size,
    reserveBytes: 1024,
    trust: (file, _) => windowsDistributionTrust(file, thumbprint),
  ).verify(trusted.absolute.path, '2.0.0');
  final accepted = await check(pin.toLowerCase(), await trusted.length());
  final mismatch = await check('0' * 40, 1);
  try {
    await check(pin, 1 << 60);
    throw StateError('Unexpected installation capacity');
  } on UpdateSpaceException catch (error) {
    if (error.phase != UpdateSpacePhase.install ||
        error.requiredBytes != 1 << 60 ||
        error.availableBytes <= 0) {
      rethrow;
    }
    stdout.writeln(
      'Preflight rejected an oversized signed fixture on the target volume',
    );
  }
  if (!accepted || mismatch) {
    final system = Platform.environment['SystemRoot']!;
    final probe = await Process.run(
      '$system'
      r'\System32\WindowsPowerShell\v1.0\powershell.exe',
      [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'$signature = Get-AuthenticodeSignature -LiteralPath $env:KIT_CHECK_PATH; '
            r'$signature.Status; $signature.SignerCertificate.Thumbprint -eq $env:KIT_PIN',
      ],
      environment: {'KIT_CHECK_PATH': trusted.absolute.path, 'KIT_PIN': pin},
    );
    throw StateError(
      'Windows pin check failed (accepted=$accepted, mismatch=$mismatch, '
      'diagnostic=${probe.exitCode}, ${probe.stdout}, ${probe.stderr})',
    );
  }
  final package = File(args[2]);
  const expected = (
    name: 'Kit.Fixture',
    publisher: 'CN=Kit Fixture',
    version: '2.0.0.0',
    architecture: 'x64',
  );
  if (await msixPackageIdentity(package) != expected) {
    throw StateError('Could not read the Windows SDK package identity');
  }
  for (final fixture in args.skip(3)) {
    if (!await File(fixture).exists() ||
        await msixPackageIdentity(File(fixture)) != null) {
      throw StateError('Expected a rejected MSIX fixture');
    }
  }
  stdout.writeln(
    'Verified MSIX metadata and rejected duplicate, DTD and oversized manifests',
  );
  final root = await Directory.systemTemp.createTemp('kit msix ');
  final key = await Ed25519().newKeyPair();
  final envelope = await Release(
    app: 'fixture',
    channel: 'stable',
    target: 'windows-x64',
    version: '2.0.0',
    sequence: 1,
    installer: await Artifact.fromFile(package),
  ).sign(key);
  final client = MockClient(
    (r) async => r.url.path == '/update.json'
        ? http.Response(envelope, 200)
        : http.Response.bytes(await package.readAsBytes(), 200),
  );
  bool? verdict;
  final kit = UpdateKit(
    app: 'fixture',
    channel: 'stable',
    target: 'windows-x64',
    current: '1.0.0',
    abi: 'installer',
    feed: Uri.https('updates.invalid', '/update.json'),
    storage: root,
    publicKey: base64Encode((await key.extractPublicKey()).bytes),
    freeBytes: availableBytes,
    client: client,
    installerTrust: (file) async {
      if (await msixPackageIdentity(file) != expected) {
        throw StateError('Staged MSIX identity changed');
      }
      verdict = await windowsDistributionTrust(file, pin);
      return false; // Never delegate to Explorer even if this probe fails.
    },
  );
  try {
    final offer = (await kit.check())!;
    await kit.download(offer);
    final staged = (await kit.pendingInstaller())!;
    if (!staged.installer!.name.endsWith('.msix')) {
      throw StateError('Missing MSIX');
    }
    try {
      await kit.launchInstaller(expected: staged);
      throw StateError('Unexpected handoff');
    } on FormatException {
      if (verdict != false || kit.lastEvent?.phase != Phase.failed) {
        throw StateError('Expected a native trust rejection');
      }
    }
    await kit.discardStaged(staged);
    if (await kit.pendingInstaller() != null) {
      throw StateError('MSIX still staged');
    }
    stdout.writeln(
      'Verified Authenticode pinning and blocked an unsigned MSIX before handoff',
    );
  } finally {
    kit.dispose();
    client.close();
    await root.delete(recursive: true);
  }
}
