// Reconstruct a real Flutter release, verify its seal and wait for one frame.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/preflight.dart';
import 'package:flutter_update_kit/runner_patch.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

Future<void> main() async {
  final base = Directory('build/probe-base').absolute;
  final next = Directory('build/probe-next').absolute;
  final target = Platform.operatingSystem;
  final entry = Platform.isWindows
      ? 'update_kit_example.exe'
      : 'update_kit_example';
  const app = 'probe';
  final key = await Ed25519().newKeyPair();
  final signature = await signBundle(base, app, '1.0.0', entry, key);
  final patch = await buildRunnerPatch(
    installed: base,
    updated: next,
    target: target,
    app: app,
    entry: entry,
    current: '1.0.0',
    version: '1.0.1',
    signer: key,
    adaptive: true,
  );
  final staging = await Directory('build').absolute.createTemp('probe-');
  final supervisor = BundleSupervisor(
    app: app,
    entry: entry,
    journal: File(p.join(staging.path, 'journal.json')),
    key: await key.extractPublicKey(),
  );
  // The installer fixture is deliberately inert. It exercises verification
  // and discard only. The real application below runs from the signed slot.
  final fallback = Uint8List(patch.length + 1);
  final name = Platform.isWindows ? 'full.exe' : 'full.AppImage';
  final signer = await Ed25519().newKeyPair();
  final release = Release(
    app: app,
    target: '$target-x64',
    channel: 'stable',
    abi: 'probe-v1',
    version: '1.0.1',
    baseline: '1.0.0',
    sequence: 1,
    installer: Artifact(
      name,
      fallback.length,
      sha256.convert(fallback).toString(),
    ),
    aot: Artifact('code.aot', patch.length, sha256.convert(patch).toString()),
  );
  final wire = await release.sign(signer);
  var missing = true;
  var feedRequests = 0;
  var patchRequests = 0;
  var nativeRequests = 0;
  final transport = MockClient((request) async {
    final path = request.url.pathSegments.last;
    if (path == 'update.json') {
      feedRequests++;
      return http.Response(wire, 200);
    }
    if (path == 'code.aot') {
      patchRequests++;
      return missing ? http.Response('', 404) : http.Response.bytes(patch, 200);
    }
    if (path != name) throw StateError('Unknown asset');
    nativeRequests++;
    return http.Response.bytes(fallback, 200);
  });
  final kit = UpdateKit(
    app: app,
    target: release.target,
    channel: release.channel,
    abi: release.abi!,
    current: '1.0.0',
    publicKey: base64Encode((await signer.extractPublicKey()).bytes),
    storage: staging,
    feed: Uri.https('updates.invalid', '/update.json'),
    freeBytes: availableBytes,
    client: transport,
    recheckAot: true,
  );
  late final BundleSlot staged;
  try {
    final offer = (await kit.check())!;
    Future<AotDelivery> deliver() => kit.stageAotOrFallback(
      offer,
      runningVersion: '1.0.0',
      approveFallback: (native, reason) async =>
          missing &&
          reason == AotFallbackReason.unavailable &&
          native.release.installer?.name == name,
      stage: (bytes) async {
        staged = await stageRunnerPatch(
          supervisor: supervisor,
          base: BundleSlot(base, '1.0.0', signature),
          staging: staging,
          target: target,
          version: offer.release.version,
          patch: bytes,
          freeBytes: availableBytes,
        );
      },
    );
    if (await deliver() != AotDelivery.installerStaged) {
      throw StateError('Missing fallback installation');
    }
    await kit.discardStaged((await kit.pendingInstaller())!);
    missing = false;
    if (await deliver() != AotDelivery.patchStaged ||
        kit.lastEvent?.update?.stagedAot != true ||
        await kit.pendingInstaller() != null ||
        feedRequests != 6 ||
        patchRequests != 2 ||
        nativeRequests != 1) {
      throw StateError('Unexpected code or installer transfer');
    }
    stdout.writeln(
      '$target verified the signed fallback and independent runner key',
    );
  } finally {
    kit.dispose();
    transport.close();
  }
  final process = await Process.start(
    p.join(staged.root.path, entry),
    const [],
    workingDirectory: staged.root.path,
    mode: ProcessStartMode.inheritStdio,
  );
  final result = await process.exitCode.timeout(
    const Duration(seconds: 45),
    onTimeout: () {
      process.kill();
      throw StateError('Runner did not render a frame');
    },
  );
  if (result != 42) throw StateError('Unexpected runner exit $result');
  stdout.writeln(
    '$target rendered the reconstructed AOT, ${patch.length} patch bytes',
  );
}
