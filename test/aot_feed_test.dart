// Exercise signed fallback selection and the boundary before native staging.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/macos.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final bytes = List.generate(1024, (i) => i % 256);
  final patch = Artifact(
    'revision.aot',
    bytes.length,
    sha256.convert(bytes).toString(),
  );
  Release release({
    int sequence = 1,
    int rollout = 100,
    String abi = 'runner-2',
    String? baseline = '1.0.0',
    Artifact? asset,
    int? installerSize,
    Set<String> revoked = const {},
  }) => Release(
    app: 'demo',
    channel: 'stable',
    target: installerSize == null ? 'macos-arm64' : 'windows-x64',
    version: '1.2.0',
    abi: abi,
    baseline: baseline,
    sequence: sequence,
    rollout: rollout,
    revoked: revoked,
    aot: asset ?? patch,
    sparkle: installerSize == null,
    installer: installerSize == null
        ? null
        : Artifact('app.exe', installerSize, patch.digest),
  );

  late SimpleKeyPair signer;
  late Directory root;
  late String wire;
  late List<int> payload;
  late UpdateKit client;
  late List<String> hits;
  late int free;
  late Future<void> Function()? during;
  setUp(() async {
    signer = await Ed25519().newKeyPair();
    root = await Directory.systemTemp.createTemp();
    hits = [];
    payload = bytes;
    free = bytes.length + 4096;
    during = null;
    wire = await release().sign(signer);
    client = UpdateKit(
      app: 'demo',
      channel: 'stable',
      target: 'macos-arm64',
      current: '1.0.0',
      abi: 'runner-2',
      storage: root,
      publicKey: base64Encode((await signer.extractPublicKey()).bytes),
      feed: Uri.https('example.org', '/update.json'),
      cohort: 0,
      reserveBytes: 4096,
      freeBytes: (_) async => free,
      client: MockClient((req) async {
        hits.add(req.url.path);
        if (req.url.path == '/update.json') return http.Response(wire, 200);
        expect(req.url.path, '/revision.aot');
        await during?.call();
        return http.Response.bytes(payload, 200);
      }),
    );
  });
  tearDown(() async {
    client.dispose();
    await root.delete(recursive: true);
  });
  test('legacy host sees Sparkle, opted in host stages only a newer compatible patch', () async {
    final offer = (await client.check())!;
    expect(offer.kind, UpdateKind.sparkle);
    expect(offer.artifact, isNull);
    expect(client.canStageAot(offer, runningVersion: '1.2.0'), isFalse);
    expect(client.canStageAot(offer, runningVersion: '1.1.0'), isTrue);
    var calls = 0;
    expect(
      await client.stageAot(
        offer,
        runningVersion: '1.1.0',
        stage: (data) async {
          expect(data, bytes);
          calls++;
        },
      ),
      isTrue,
    );
    expect(calls, 1);
    expect(client.lastEvent!.phase, Phase.ready);
    expect(client.lastEvent!.transferred, patch.size);
    expect(client.lastEvent!.received, patch.size);
    expect(client.lastEvent!.update!.stagedAot, isTrue);
    expect(offer.stagedAot, isFalse);
    expect(await client.pendingInstaller(), isNull);
    expect(hits, ['/update.json', '/revision.aot']);
    expect(
      await root
          .list(recursive: true)
          .where((item) => item.path.endsWith('.aot'))
          .isEmpty,
      isTrue,
    );
  });
  test('a stricter host refuses a carried AOT offer before handoff', () async {
    final offer = (await client.check())!;
    final guarded = UpdateKit(
      app: 'demo',
      channel: 'stable',
      target: 'macos-arm64',
      current: '1.0.0',
      abi: 'runner-2',
      storage: root,
      publicKey: base64Encode((await signer.extractPublicKey()).bytes),
      feed: Uri.https('example.org', '/update.json'),
      minimumSequence: 2,
      client: MockClient((_) async => fail('Unexpected network request')),
    );
    addTearDown(guarded.dispose);
    expect(guarded.canStageAot(offer, runningVersion: '1.0.0'), isFalse);
    await expectLater(
      guarded.stageAotOrFallback(
        offer,
        runningVersion: '1.0.0',
        stage: (_) async => fail('Unexpected staging'),
        approveFallback: (_, _) async => fail('Unexpected fallback'),
      ),
      throwsFormatException,
    );
  });

  test('policy, version and baseline gate transport', () async {
    final offer = (await client.check())!;
    Future<void> never(Uint8List _) async => fail('Unexpected staging');
    expect(
      await client.stageAot(offer, runningVersion: '1.3.0', stage: never),
      isFalse,
    );
    wire = await release(sequence: 2, abi: 'other').sign(signer);
    final next = (await client.check())!;
    expect(
      await client.stageAot(next, runningVersion: '1.0.0', stage: never),
      isFalse,
    );
    await expectLater(
      client.stageAot(offer, runningVersion: '1.0.0', stage: never),
      throwsFormatException,
    );
    wire = await release(sequence: 3, revoked: {'1.2.0'}).sign(signer);
    expect(await client.check(), isNull);
    expect(hits, everyElement('/update.json'));
  });
  test('space, oversized HTTP response, corrupted bytes and cancellation prevent handoff', () async {
    final offer = (await client.check())!;
    Future<bool> stage() => client.stageAot(
      offer,
      runningVersion: '1.0.0',
      stage: (_) async => fail('Unexpected staging'),
    );
    free--;
    await expectLater(stage(), throwsA(isA<FileSystemException>()));
    expect(hits, ['/update.json']);
    free = bytes.length + 4096;
    payload = [...bytes, 0];
    await expectLater(stage(), throwsA(isA<HttpException>()));
    payload = bytes.reversed.toList();
    await expectLater(stage(), throwsFormatException);
    payload = bytes;
    during = () async => client.cancel();
    await expectLater(stage(), throwsA(isA<http.RequestAbortedException>()));
  });
  test(
    'policy refresh during transfer stops an otherwise valid patch',
    () async {
      final offer = (await client.check())!;
      during = () async {
        final file = await root
            .list(recursive: true)
            .firstWhere((item) => item.path.endsWith('policy.json'));
        await File(file.path)
            .writeAsString(await release(sequence: 2, rollout: 0).sign(signer));
      };
      await expectLater(
        client.stageAot(
          offer,
          runningVersion: '1.0.0',
          stage: (_) async => fail('stale policy'),
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'AOT metadata is constrained and a new version cannot inherit old code',
    () {
      expect(() => release(sequence: 0), throwsFormatException);
      expect(() => release(baseline: null), throwsFormatException);
      expect(() => release(abi: ''), throwsFormatException);
      expect(
        () => release(
          asset: Artifact('bad.aot', 128 * 1024 * 1024 + 257, patch.digest),
        ),
        throwsFormatException,
      );
      expect(
        release()
            .promote(toChannel: 'beta', toVersion: '1.2.0', nextSequence: 2)
            .aot,
        patch,
      );
      expect(
        release()
            .promote(toChannel: 'beta', toVersion: '1.3.0', nextSequence: 2)
            .aot,
        isNull,
      );
    },
  );
  test('a truncated macOS patch never enters the method channel', () async {
    await expectLater(
      MacAotUpdates.stage(Uint8List(248)),
      throwsFormatException,
    );
  });
}
