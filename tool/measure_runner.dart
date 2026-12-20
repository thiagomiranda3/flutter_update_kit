// Measure staging in a fresh compiled process, separate from the publisher.
// Uses the Linux directory layout as a fixture. Neither image is executed.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/runner_patch.dart';
import 'package:flutter_update_kit/supervisor.dart';

Future<void> main(List<String> args) async {
  final reuse = args.length == 2 && args.last == '--reuse';
  final pressure = args.length == 2 && args.last == '--pressure';
  if (args.length != 1 && args.length != 3 && !reuse && !pressure) {
    throw ArgumentError(
      'measure_runner DIRECTORY [BASE_IMAGE NEXT_IMAGE | --reuse | --pressure]',
    );
  }
  final root = Directory(args.first);
  final base = Directory('${root.path}/base');
  final meta = File('${root.path}/fixture.json');
  final patch = File('${root.path}/delta');
  const app = 'bench';
  const entry = 'demo';
  const current = '1.0.0';
  const version = '2.0.0';
  if (args.length == 3) {
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw ArgumentError('Use a fresh directory for preparation');
    }
    await root.create();
    final next = Directory('${root.path}/next');
    for (final (dir, image) in [(base, args[1]), (next, args[2])]) {
      await Directory('${dir.path}/lib').create(recursive: true);
      await File('${dir.path}/$entry').writeAsString('fixture');
      await File(image).copy('${dir.path}/lib/libapp.so');
    }
    final key = await Ed25519().newKeyPair();
    await patch.writeAsBytes(
      await buildRunnerPatch(
        installed: base,
        updated: next,
        target: 'linux',
        app: app,
        entry: entry,
        current: current,
        version: version,
        signer: key,
        adaptive: true,
      ),
    );
    await meta.writeAsString(
      jsonEncode({
        'public': base64Encode((await key.extractPublicKey()).bytes),
        'signature': await signBundle(base, app, current, entry, key),
      }),
    );
    return;
  }

  final data = jsonDecode(await meta.readAsString());
  final supervisor = BundleSupervisor(
    app: app,
    entry: entry,
    journal: File('${root.path}/state'),
    key: SimplePublicKey(
      base64Decode(data['public']),
      type: KeyPairType.ed25519,
    ),
  );
  final scratch = reuse
      ? await Directory('${root.path}/reusable').create()
      : await root.createTemp('measure-');
  final before = await scratch.list().length;
  try {
    final bytes = await patch.readAsBytes();
    const reserve = 1 << 20;
    final slot = BundleSlot(base, current, data['signature']);
    var treeBytes = 0;
    if (pressure) {
      final next = Directory('${root.path}/next');
      await for (final node in next.list(recursive: true, followLinks: false)) {
        if (node is File) treeBytes += await node.length();
      }
      try {
        await stageRunnerPatch(
          supervisor: supervisor,
          base: slot,
          staging: scratch,
          target: 'linux',
          version: version,
          patch: bytes,
          freeBytes: (_) async => treeBytes + reserve - 1,
          reserveBytes: reserve,
        );
        throw StateError('Staged despite insufficient free space');
      } on UpdateSpaceException catch (error) {
        if (error.phase != UpdateSpacePhase.runnerStaging ||
            error.requiredBytes != treeBytes ||
            await scratch.list().length != before) {
          throw StateError('Unexpected staging preflight result');
        }
      }
    }
    var gap = 0;
    var previous = 0;
    final clock = Stopwatch()..start();
    void sample() {
      final now = clock.elapsedMicroseconds;
      gap = max(gap, now - previous);
      previous = now;
    }

    final timer = Timer.periodic(
      const Duration(milliseconds: 2),
      (_) => sample(),
    );
    try {
      await stageRunnerPatch(
        supervisor: supervisor,
        base: slot,
        staging: scratch,
        target: 'linux',
        version: version,
        patch: bytes,
        reuseStaged: reuse,
        freeBytes: pressure ? (_) async => treeBytes + reserve : null,
        reserveBytes: pressure ? reserve : 0,
      );
    } finally {
      timer.cancel();
      clock.stop();
      sample();
    }
    stdout.writeln(
      jsonEncode({
        'elapsedUs': clock.elapsedMicroseconds,
        'maxGapUs': gap,
        'peakRss': ProcessInfo.maxRss,
        'patchBytes': bytes.length,
        if (pressure) 'treeBytes': treeBytes,
        if (pressure) 'shortageRejected': true,
        'newTrees': await scratch.list().length - before,
      }),
    );
  } finally {
    if (!reuse) await scratch.delete(recursive: true);
  }
}
