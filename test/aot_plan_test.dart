// From a signed release to a verified candidate, without executing the fixture.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/aot_plan.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/runner_patch.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final target in ['linux', 'windows']) {
    test(
      '$target publishes the best compatible patch and retains the installer',
      () async {
        final temp = await Directory.systemTemp.createTemp();
        addTearDown(() => temp.delete(recursive: true));
        final base = await temp.createTemp('base');
        final next = await temp.createTemp('next');
        final runner = target == 'linux' ? 'app' : 'app.exe';
        final image = target == 'linux' ? 'lib/libapp.so' : 'data/app.so';
        final fallback = target == 'linux' ? 'app.AppImage' : 'app.exe';
        final feedKey = await Ed25519().newKeyPair();
        final runnerKey = await Ed25519().newKeyPair();
        for (final dir in [base, next]) {
          await File('${dir.path}/$runner').writeAsString('native');
          File('${dir.path}/$image')
            ..createSync(recursive: true)
            ..writeAsStringSync(dir == base ? 'before' : 'after');
        }
        Future<AotPlan> build(int maxBytes) => planAot(
          target: '$target-x64',
          installed: base,
          updated: next,
          app: 'demo',
          current: '1.0.0',
          version: '1.1.0',
          sequence: 1,
          signer: runnerKey,
          entry: runner,
          nativeBytes: maxBytes,
        );
        final patch = (await build(4096)).patch!;
        expect((await build(patch.length)).patch, isNull);
        final installer = List.filled(4096, 112);
        Artifact asset(String name, List<int> data) =>
            Artifact(name, data.length, sha256.convert(data).toString());
        final wire = await Release(
          app: 'demo',
          channel: 'stable',
          target: '$target-x64',
          version: '1.1.0',
          baseline: '1.0.0',
          abi: 'runner',
          sequence: 1,
          aot: asset('code.aot', patch),
          installer: asset(fallback, installer),
        ).sign(feedKey);
        final kit = UpdateKit(
          app: 'demo',
          channel: 'stable',
          target: '$target-x64',
          current: '1.0.0',
          abi: 'runner',
          storage: temp,
          publicKey: base64Encode((await feedKey.extractPublicKey()).bytes),
          feed: Uri.https('example.org', '/update.json'),
          client: MockClient((r) async {
            if (r.url.path == '/update.json') return http.Response(wire, 200);
            if (r.url.path == '/code.aot') {
              return http.Response.bytes(patch, 200);
            }
            expect(r.url.path, '/$fallback');
            return http.Response.bytes(installer, 200);
          }),
        );
        addTearDown(kit.dispose);
        final offer = (await kit.check())!;
        expect(offer.kind, UpdateKind.installer);
        final signed = BundleSlot(
          base,
          '1.0.0',
          await signBundle(base, 'demo', '1.0.0', runner, runnerKey),
        );
        Future<bool> stage(SimpleKeyPair key) => kit.stageAot(
          offer,
          runningVersion: '1.0.0',
          stage: (bytes) async {
            final supervisor = BundleSupervisor(
              app: 'demo',
              entry: runner,
              journal: File('${temp.path}/state'),
              key: await key.extractPublicKey(),
            );
            final slot = await stageRunnerPatch(
              supervisor: supervisor,
              base: signed,
              staging: temp,
              target: target,
              version: offer.release.version,
              patch: bytes,
            );
            await supervisor.verifySlot(slot);
            expect(
              await File('${slot.root.path}/$image').readAsString(),
              'after',
            );
          },
        );
        await expectLater(stage(feedKey), throwsFormatException);
        expect(await stage(runnerKey), isTrue);
        expect(await File('${base.path}/$image').readAsString(), 'before');
        await kit.download(offer);
        expect((await kit.pendingInstaller())!.version, '1.1.0');
        await expectLater(stage(runnerKey), throwsFormatException);
        await File('${next.path}/$runner').writeAsString('different');
        expect((await build(4096)).patch, isNull);
      },
    );
  }
}
