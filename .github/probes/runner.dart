// Reconstruct a real Flutter release, verify its seal and wait for one frame.
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/preflight.dart';
import 'package:flutter_update_kit/runner_patch.dart';
import 'package:flutter_update_kit/supervisor.dart';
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
  final staged = await stageRunnerPatch(
    supervisor: supervisor,
    base: BundleSlot(base, '1.0.0', signature),
    staging: staging,
    target: target,
    version: '1.0.1',
    patch: patch,
    freeBytes: availableBytes,
  );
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
    '$target rendered the reconstructed AOT, ${patch.length} bytes transferred',
  );
}
