// Verify both runner layouts with real file trees and detached slot signatures.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/runner_patch.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:path/path.dart' as p;

void main() {
  for (final target in ['windows', 'linux']) {
    test(
      '$target AOT insertion, deletion, replay, tampering and native drift',
      () async {
        final root = await Directory.systemTemp.createTemp();
        addTearDown(() => root.delete(recursive: true));
        final base = await root.createTemp('base');
        final next = await root.createTemp('next');
        final name = target == 'windows'
            ? p.join('data', 'app.so')
            : p.join('lib', 'libapp.so');
        final entry = target == 'windows' ? 'demo.exe' : 'demo';
        final key = await Ed25519().newKeyPair();
        final supervisor = BundleSupervisor(
          app: 'demo',
          entry: entry,
          journal: File(p.join(root.path, 'state')),
          key: await key.extractPublicKey(),
        );
        final rng = Random(1234);
        final source = List.generate(128 * 1024, (_) => rng.nextInt(256));
        for (final dir in [base, next]) {
          File(p.join(dir.path, entry))
              .writeAsStringSync('identical native runner');
          File(p.join(dir.path, name))
            ..createSync(recursive: true)
            ..writeAsBytesSync(source);
        }
        final slot = BundleSlot(
          base,
          '1.0.0',
          await signBundle(base, 'demo', '1.0.0', entry, key),
        );
        Future<Uint8List> build() => buildRunnerPatch(
          installed: base,
          updated: next,
          target: target,
          adaptive: true,
          app: 'demo',
          entry: entry,
          current: '1.0.0',
          version: '1.0.1',
          signer: key,
        );
        Future<BundleSlot> stage(Uint8List bytes, [String version = '1.0.1']) =>
            stageRunnerPatch(
              supervisor: supervisor,
              base: slot,
              staging: root,
              target: target,
              version: version,
              patch: bytes,
            );
        for (final content in [
          [...source.take(20), 1, 2, 3, ...source.skip(20)],
          [...source.take(100), ...source.skip(200)],
          [...source.take(1024), 0, ...source.skip(1025)],
          List.filled(source.length, 0),
          [...source.skip(16384), ...source.take(16384)],
        ]) {
          File(p.join(next.path, name)).writeAsBytesSync(content);
          final data = await build();
          expect(data.length, lessThan(4096));
          final staged = await stage(data);
          expect(
            File(p.join(staged.root.path, name)).readAsBytesSync(),
            content,
          );
          await expectLater(stage(data, '1.0.2'), throwsFormatException);
          final count = await root.list().length;
          data.last ^= 1;
          await expectLater(stage(data), throwsFormatException);
          expect(await root.list().length, count);
          data.last ^= 1;
          data[0] ^= 1;
          await expectLater(stage(data), throwsFormatException);
        }
        final bytes = await build();
        final body = bytes.indexOf(10, 64);
        final fields = jsonDecode(
          utf8.decode(bytes.sublist(64, body)),
        ) as Map<String, dynamic>;
        final originalCount = await root.list().length;
        for (final header in [
          [255],
          utf8.encode('{"private":"unterminated'),
          utf8.encode('[]'),
          for (final update in [
            {'size': 12.5},
            {'offset': null},
            {
              'signature': ['invalid'],
            },
            {'signature': '!' * 88},
            {'signature': base64Encode(List.filled(65, 0))},
            {'digest': 'X' * 64},
            {'codec': 'full', 'offset': 1},
            {'codec': 'xor', 'offset': 0},
          ])
            utf8.encode(jsonEncode({...fields, ...update})),
        ]) {
          final seal = await Ed25519().sign(header, keyPair: key);
          final invalid = Uint8List.fromList([
            ...seal.bytes,
            ...header,
            ...bytes.skip(body),
          ]);
          await expectLater(
            stageRunnerPatch(
              supervisor: supervisor,
              base: slot,
              staging: root,
              target: target,
              version: '1.0.1',
              patch: invalid,
              freeBytes: (_) async => fail('Should not start staging'),
            ),
            throwsA(
              isA<FormatException>().having((e) => e.source, 'source', isNull),
            ),
          );
        }
        await expectLater(
          stage(Uint8List(8192)..[4161] = 10),
          throwsFormatException,
        );
        await expectLater(
          stage(bytes.sublist(0, body + 1)),
          throwsFormatException,
        );
        expect(await root.list().length, originalCount);
        final reusableRoot = await root.createTemp('reuse-');
        Future<BundleSlot> reuse(
          Uint8List patch, {
          int free = 1048576,
          bool trust = true,
        }) => stageRunnerPatch(
          supervisor: BundleSupervisor(
            app: 'demo',
            entry: entry,
            journal: supervisor.journal,
            key: supervisor.key,
            platformCheck: (candidate) async =>
                candidate.signature == slot.signature || trust,
          ),
          base: slot,
          staging: reusableRoot,
          target: target,
          version: '1.0.1',
          patch: patch,
          reuseStaged: true,
          reserveBytes: 4096,
          freeBytes: (_) async => free,
        );
        final cached = await reuse(bytes);
        final reused = await reuse(bytes, free: 4096);
        expect(reused.root.path, cached.root.path);
        expect(await reusableRoot.list().length, 1);
        await expectLater(
          reuse(bytes, free: 4095),
          throwsA(isA<UpdateSpaceException>()),
        );
        await expectLater(reuse(bytes, trust: false), throwsFormatException);
        final corrupt = Uint8List.fromList(bytes);
        corrupt.last ^= 1;
        await expectLater(reuse(corrupt), throwsFormatException);
        final damaged = File(p.join(cached.root.path, entry));
        await damaged.writeAsString('damaged');
        await expectLater(reuse(bytes), throwsFormatException);
        expect(await damaged.readAsString(), 'damaged');
        expect(await reusableRoot.list().length, 1);
        if (!Platform.isWindows) {
          final old = await cached.root.rename(
            p.join(reusableRoot.path, 'old'),
          );
          await Link(cached.root.path).create(old.path);
          await expectLater(reuse(bytes), throwsFormatException);
        }
        final requiredSpace = source.length + 'identical native runner'.length;
        Future<BundleSlot> limited(int available) => stageRunnerPatch(
          supervisor: supervisor,
          base: slot,
          staging: root,
          target: target,
          version: '1.0.1',
          patch: bytes,
          reserveBytes: 4096,
          freeBytes: (dir) async {
            expect(dir.path, root.path);
            return available + 4096;
          },
        );
        final oldCount = await root.list().length;
        await expectLater(
          limited(requiredSpace - 1),
          throwsA(
            isA<UpdateSpaceException>()
                .having((e) => e.phase, 'phase', UpdateSpacePhase.runnerStaging)
                .having((e) => e.requiredBytes, 'bytes', requiredSpace)
                .having((e) => e.reserveBytes, 'reserve', 4096),
          ),
        );
        expect(await root.list().length, oldCount);
        expect((await limited(requiredSpace)).version, '1.0.1');
        expect(File(p.join(base.path, name)).readAsBytesSync(), source);
        // A smaller revision fits even when the base image would not.
        final small = source.take(1024).toList();
        File(p.join(next.path, name)).writeAsBytesSync(small);
        final smaller = await build();
        // A second signed payload for the same version has a distinct key.
        final replacement = await reuse(smaller);
        expect(replacement.root.path, isNot(cached.root.path));
        final exact = 'identical native runner'.length + small.length;
        final shrunk = await stageRunnerPatch(
          supervisor: supervisor,
          base: slot,
          staging: root,
          target: target,
          version: '1.0.1',
          patch: smaller,
          reserveBytes: 1000,
          freeBytes: (_) async => 1000 + exact,
        );
        expect(File(p.join(shrunk.root.path, name)).readAsBytesSync(), small);
        expect(File(p.join(base.path, name)).readAsBytesSync(), source);
        if (!Platform.isWindows) {
          final path = p.join(next.path, name);
          final result = await Process.run('chmod', ['755', path]);
          expect(result.exitCode, 0);
          await expectLater(build(), throwsFormatException);
          final original = p.join(base.path, name);
          expect(
            (await Process.run('chmod', ['444', path, original])).exitCode,
            0,
          );
          final readOnly = BundleSlot(
            base,
            slot.version,
            await signBundle(base, 'demo', slot.version, entry, key),
          );
          final staged = await stageRunnerPatch(
            supervisor: supervisor,
            base: readOnly,
            staging: root,
            target: target,
            version: '1.0.1',
            patch: await build(),
          );
          final resultFile = File(p.join(staged.root.path, name));
          expect(resultFile.readAsBytesSync(), small);
          expect((await resultFile.stat()).mode & 511, 292);
          expect((await File(original).stat()).mode & 511, 292);
        }
        File(p.join(next.path, entry)).writeAsStringSync('changed');
        await expectLater(build(), throwsFormatException);
      },
    );
  }
}
