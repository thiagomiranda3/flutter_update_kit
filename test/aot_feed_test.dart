// Exercise signed fallback selection and the boundary before native staging.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/macos.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
  test(
    'only a patch inside the host ceiling reaches the macOS channel',
    () async {
      const channel = MethodChannel('flutter_update_kit/macos');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'aotStage');
        expect(call.arguments, bytes);
        calls++;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final key = base64Encode((await signer.extractPublicKey()).bytes);
      UpdateKit capped(int limit) => UpdateKit(
        app: 'demo',
        channel: 'stable',
        target: 'macos-arm64',
        current: '1.0.0',
        abi: 'runner-2',
        storage: root,
        maxAotPatchBytes: limit,
        publicKey: key,
        feed: client.feed,
        client: MockClient((request) async {
          hits.add(request.url.path);
          return http.Response.bytes(bytes, 200);
        }),
      );
      expect(() => capped(-1), throwsArgumentError);
      final offer = (await client.check())!;
      for (final limit in [0, bytes.length - 1, bytes.length]) {
        final guarded = capped(limit);
        try {
          final allowed = limit == bytes.length;
          expect(
            await guarded.stageAot(
              offer,
              runningVersion: '1.0.0',
              stage: MacAotUpdates.stage,
            ),
            allowed,
          );
          expect(calls, allowed ? 1 : 0);
          expect(hits, ['/update.json', if (allowed) '/revision.aot']);
        } finally {
          await guarded.close();
        }
      }
    },
  );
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
  for (final changed in [false, true]) {
    test(
      'AOT resumption budgets only missing bytes until the validator changes: $changed',
      () async {
        final requests = <String?>[];
        final prefix = bytes.length ~/ 2;
        final public = base64Encode((await signer.extractPublicKey()).bytes);
        UpdateKit session({int? maxPatch}) {
          final adapter = MockClient((request) async {
            if (request.url.path == '/update.json') {
              return http.Response(wire, 200);
            }
            requests.add(request.headers['range']);
            if (requests.length == 1) {
              return http.Response.bytes(
                bytes.sublist(0, prefix),
                200,
                headers: {'etag': '"v1"'},
              );
            }
            expect(request.headers['if-range'], '"v1"');
            if (changed) {
              return http.Response.bytes(bytes, 200, headers: {'etag': '"v2"'});
            }
            return http.Response.bytes(
              bytes.sublist(prefix),
              206,
              headers: {
                'etag': '"v1"',
                'content-range':
                    'bytes $prefix-${bytes.length - 1}/${bytes.length}',
              },
            );
          });
          return UpdateKit(
            app: 'demo',
            channel: 'stable',
            target: 'macos-arm64',
            current: '1.0.0',
            abi: 'runner-2',
            storage: root,
            maxAotPatchBytes: maxPatch,
            publicKey: public,
            feed: Uri.https('example.org', '/update.json'),
            client: adapter,
            retries: 0,
            cohort: 0,
            reserveBytes: 4096,
            freeBytes: (_) async => free,
          );
        }

        var stages = 0;
        Future<bool> transfer(UpdateKit adapter) async => adapter.stageAot(
          (await adapter.check())!,
          runningVersion: '1.0.0',
          stage: (data) async {
            expect(data, bytes);
            stages++;
          },
        );
        final first = session();
        await expectLater(
          transfer(first),
          throwsA(isA<http.ClientException>()),
        );
        first.dispose();
        // A download budget applies to missing bytes. The method channel
        // would still need the whole file. Reject it before a resumed GET.
        final capped = session(maxPatch: bytes.length - 1);
        expect(await transfer(capped), isFalse);
        expect(stages, 0);
        expect(requests, [null]);
        expect((await capped.downloadCacheUsage()).temporaryFiles, 2);
        await capped.close();
        final second = session(maxPatch: bytes.length);
        addTearDown(second.dispose);
        free -= prefix + 1;
        await expectLater(
          transfer(second),
          throwsA(
            isA<UpdateSpaceException>()
                .having((e) => e.phase, 'phase', UpdateSpacePhase.download)
                .having(
                  (e) => e.requiredBytes,
                  'remaining',
                  bytes.length - prefix,
                )
                .having((e) => e.reserveBytes, 'reserve', 4096)
                .having((e) => e.availableBytes, 'available', free),
          ),
        );
        expect(requests, [null]);
        expect((await second.downloadCacheUsage()).temporaryFiles, 2);
        free++;
        if (changed) {
          await expectLater(
            transfer(second),
            throwsA(
              isA<UpdateSpaceException>().having(
                (e) => e.requiredBytes,
                'restart',
                bytes.length,
              ),
            ),
          );
          expect(stages, 0);
        } else {
          expect(await transfer(second), isTrue);
          expect(stages, 1);
          expect(second.lastEvent!.transferred, bytes.length - prefix);
        }
        expect(requests, [null, 'bytes=$prefix-${bytes.length - 1}']);
        expect((await second.downloadCacheUsage()).temporaryFiles, 0);
      },
    );
  }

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
