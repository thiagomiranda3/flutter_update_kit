// A failed delivery may switch transports only within the approved release.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final patch = utf8.encode('patch');
  late Uint8List full;
  late Artifact installer;
  File? previous;
  var compare = false;
  Artifact asset(String name, List<int> bytes) =>
      Artifact(name, bytes.length, sha256.convert(bytes).toString());
  late SimpleKeyPair key;
  late Directory root;
  late UpdateKit kit;
  late Update offer;
  late String wire;
  late String target;
  late http.Response response;
  late List<String> hits;
  late List<AotFallbackReason> approvals;
  late int nativeCalls;
  late int stageCalls;
  late FutureOr<bool> Function() approve;
  late FutureOr<void> Function() onPatch;

  Future<String> sign({
    int sequence = 1,
    int rollout = 100,
    String abi = 'kit',
  }) => Release(
    app: 'demo',
    channel: 'stable',
    target: target,
    version: '1.2.0',
    sequence: sequence,
    baseline: '1.0.0',
    rollout: rollout,
    abi: abi,
    aot: asset('app.aot', patch),
    sparkle: target.startsWith('macos'),
    installer: target.startsWith('linux') ? installer : null,
  ).sign(key);

  Future<void> start({
    bool mac = false,
    int? patchCap,
    String abi = 'kit',
    bool online = false,
  }) async {
    target = mac ? 'macos-arm64' : 'linux-x64';
    wire = await sign(abi: abi);
    kit = UpdateKit(
      app: 'demo',
      target: target,
      channel: 'stable',
      current: '1.0.0',
      abi: 'kit',
      feed: Uri.https('updates.invalid', '/feed'),
      cohort: 0,
      retries: 0,
      recheckAot: online,
      maxAotPatchBytes: patchCap,
      storage: root,
      publicKey: base64Encode((await key.extractPublicKey()).bytes),
      client: MockClient((request) async {
        final path = request.url.path;
        hits.add(path);
        if (path == '/feed') return http.Response(wire, 200);
        if (path == '/app.deb') {
          if (request.headers['range'] != null) {
            const start = Artifact.blockSize;
            final range = '$start-${full.length - 1}';
            expect(request.headers['range'], 'bytes=$range');
            return http.Response.bytes(
              full.sublist(start),
              206,
              headers: {'content-range': 'bytes $range/${full.length}'},
            );
          }
          return http.Response.bytes(full, 200);
        }
        expect(path, '/app.aot');
        await onPatch();
        return response;
      }),
    );
    addTearDown(kit.dispose);
    offer = (await kit.check())!;
  }

  Future<AotDelivery> deliver({
    String running = '1.1.0',
    int? limit,
    Future<void> Function(Uint8List)? stage,
  }) => kit.stageAotOrFallback(
    offer,
    runningVersion: running,
    maxTransferBytes: limit,
    reuseFrom: previous,
    preferSmallerTransfer: compare,
    stage:
        stage ??
        (bytes) async {
          stageCalls++;
          expect(bytes, patch);
        },
    approveFallback: (native, reason) async {
      approvals.add(reason);
      expect(native.release.version, offer.release.version);
      return await approve();
    },
    onSparkle: (native) async {
      nativeCalls++;
      expect(native.kind, UpdateKind.sparkle);
    },
  );

  setUp(() async {
    key = await Ed25519().newKeyPair();
    root = await Directory.systemTemp.createTemp('fallback-');
    addTearDown(() => root.delete(recursive: true));
    full = utf8.encode('full-installer');
    installer = asset('app.deb', full);
    previous = null;
    compare = false;
    hits = [];
    approvals = [];
    stageCalls = nativeCalls = 0;
    approve = () => true;
    onPatch = () {};
    response = http.Response('', 404);
  });

  for (final enough in [false, true]) {
    test(
      'interrupted patch counts toward the installer budget: $enough',
      () async {
        await start();
        response = http.Response.bytes(patch.sublist(0, 2), 200);
        final pending = deliver(limit: full.length + (enough ? 2 : 1));
        if (enough) {
          expect(await pending, AotDelivery.installerStaged);
          expect(kit.lastEvent!.transferred, full.length);
        } else {
          await expectLater(
            pending,
            throwsA(
              isA<TransferLimitException>()
                  .having((e) => e.committed, 'committed', 2)
                  .having((e) => e.requested, 'requested', full.length),
            ),
          );
          expect(await kit.pendingInstaller(), isNull);
        }
        expect(approvals, [AotFallbackReason.transfer]);
        expect(stageCalls, 0);
        expect(hits, [
          '/feed',
          '/app.aot',
          '/feed',
          '/feed',
          if (enough) '/app.deb',
        ]);
      },
    );
  }

  test('a refused patch does not authorize automatic fallback', () async {
    await start();
    await expectLater(
      deliver(limit: 4),
      throwsA(isA<TransferLimitException>()),
    );
    expect(approvals, isEmpty);
    expect(hits, ['/feed']);
  });

  test(
    'a macOS patch cap never authorizes Sparkle or touches the payload',
    () async {
      await start(mac: true, patchCap: patch.length - 1);
      expect(kit.canStageAot(offer, runningVersion: '1.0.0'), isFalse);
      approve = () => false;
      expect(await deliver(), AotDelivery.declined);
      expect(approvals, [AotFallbackReason.incompatible]);
      expect(stageCalls, 0);
      expect(nativeCalls, 0);
      expect(hits, ['/feed', '/feed']);
    },
  );

  test(
    'only the direct patch path can enforce a transfer budget on macOS',
    () async {
      await start(mac: true);
      await expectLater(deliver(limit: 5), throwsArgumentError);
      await expectLater(
        kit.stageAot(
          offer,
          runningVersion: '1.0.0',
          maxTransferBytes: 4,
          stage: (_) async => fail('unexpected'),
        ),
        throwsA(isA<TransferLimitException>()),
      );
      expect(nativeCalls, 0);
      expect(hits, ['/feed']);
    },
  );

  for (final scenario in [
    'default',
    'resumed',
    'smaller',
    'tie',
    'larger',
    'declined',
    'withdrawn',
    'missing',
  ]) {
    test('compare a patch with remaining installer bytes: $scenario', () async {
      final tail = switch (scenario) {
        'tie' => patch.length,
        'larger' => patch.length + 1,
        _ => patch.length - 1,
      };
      const prefix = Artifact.blockSize;
      full = Uint8List(prefix + tail)..fillRange(prefix, prefix + tail, 42);
      previous = await File('${root.path}/old.deb')
          .writeAsBytes(Uint8List(prefix));
      installer = Artifact(
        'app.deb',
        full.length,
        sha256.convert(full).toString(),
        blocks: [
          sha256.convert(Uint8List(prefix)).toString(),
          sha256.convert(full.sublist(prefix)).toString(),
        ],
      );
      await start();
      if (scenario == 'resumed') {
        response = http.Response.bytes(
          patch.sublist(0, 3),
          200,
          headers: {'etag': '"code"'},
        );
        await expectLater(
          kit.stageAot(
            offer,
            runningVersion: '1.1.0',
            stage: (_) async => fail('truncated'),
          ),
          throwsA(isA<http.ClientException>()),
        );
        response = http.Response.bytes(
          patch.sublist(3),
          206,
          headers: {'etag': '"code"', 'content-range': 'bytes 3-4/5'},
        );
      } else {
        response = http.Response.bytes(patch, 200);
      }
      compare = scenario != 'default';
      if (scenario == 'missing') await previous!.delete();
      if (scenario == 'declined') approve = () => false;
      if (scenario == 'withdrawn') wire = await sign(sequence: 2, rollout: 0);
      final expected = switch (scenario) {
        'larger' ||
        'default' ||
        'missing' ||
        'resumed' => AotDelivery.patchStaged,
        'declined' => AotDelivery.declined,
        'withdrawn' => AotDelivery.changed,
        _ => AotDelivery.installerStaged,
      };
      expect(await deliver(), expected);
      final staged = expected == AotDelivery.installerStaged;
      final code = expected == AotDelivery.patchStaged;
      expect(stageCalls, code ? 1 : 0);
      expect(approvals, [
        if (staged || scenario == 'declined') AotFallbackReason.incompatible,
      ]);
      expect(hits, [
        '/feed',
        if (scenario == 'resumed') '/app.aot',
        code ? '/app.aot' : '/feed',
        if (staged) ...['/feed', '/app.deb'],
      ]);
      if (scenario == 'resumed') expect(kit.lastEvent!.transferred, 2);
      if (staged) {
        expect(kit.lastEvent!.transferred, tail);
        expect((await kit.pendingInstaller())!.version, '1.2.0');
      }
    });
  }

  for (final change in ['before', 'during', 'none']) {
    test('online patch staging rechecks exact policy: $change', () async {
      await start(online: true);
      response = http.Response.bytes(patch, 200);
      if (change == 'before') wire = await sign(sequence: 2);
      if (change == 'during') {
        onPatch = () async {
          wire = await sign(sequence: 2, rollout: 0);
        };
      }
      expect(
        await deliver(),
        change == 'none' ? AotDelivery.patchStaged : AotDelivery.changed,
      );
      expect(stageCalls, change == 'none' ? 1 : 0);
      expect(approvals, isEmpty);
      expect(nativeCalls, 0);
      expect(hits, [
        '/feed',
        '/feed',
        if (change != 'before') ...['/app.aot', '/feed'],
      ]);
      expect((await kit.downloadCacheUsage()).temporaryFiles, 0);
    });
  }

  test(
    'direct staging reports a changed release separately from incompatibility',
    () async {
      await start(mac: true, online: true);
      response = http.Response.bytes(patch, 200);
      onPatch = () async {
        wire = await sign(sequence: 2);
      };
      await expectLater(
        kit.stageAot(
          offer,
          runningVersion: '1.0.0',
          stage: (_) async => fail('No staging after a policy change'),
        ),
        throwsStateError,
      );
      expect(hits, ['/feed', '/feed', '/app.aot', '/feed']);
    },
  );

  test(
    'a compatible patch transfers once and never requests native approval',
    () async {
      await start();
      response = http.Response.bytes(patch, 200);
      expect(await deliver(), AotDelivery.patchStaged);
      expect(stageCalls, 1);
      expect(approvals, isEmpty);
      expect(hits, ['/feed', '/app.aot']);
      expect(await kit.pendingInstaller(), isNull);
    },
  );

  test(
    'a missing patch leads to a verified installer after explicit consent',
    () async {
      await start();
      approve = () async {
        expect(hits, ['/feed', '/app.aot', '/feed']);
        await expectLater(kit.check(), throwsStateError);
        return true;
      };
      expect(await deliver(), AotDelivery.installerStaged);
      expect(approvals, [AotFallbackReason.unavailable]);
      expect(hits, ['/feed', '/app.aot', '/feed', '/feed', '/app.deb']);
      expect((await kit.pendingInstaller())!.version, '1.2.0');
      expect(stageCalls + nativeCalls, 0);
      expect(kit.lastEvent!.update!.stagedAot, isFalse);
    },
  );

  test(
    'an incompatible runner can decline before downloading anything',
    () async {
      await start(abi: 'other');
      approve = () => false;
      expect(await deliver(), AotDelivery.declined);
      expect(approvals, [AotFallbackReason.incompatible]);
      expect(hits, ['/feed', '/feed']);
      expect(stageCalls + nativeCalls, 0);
    },
  );

  test(
    'transport retries exhausted on macOS request native flow exactly once',
    () async {
      await start(mac: true);
      response = http.Response('', 503);
      expect(await deliver(), AotDelivery.sparkleRequested);
      expect(nativeCalls, 1);
      expect(stageCalls, 0);
      expect(approvals, [AotFallbackReason.transfer]);
      expect(hits, ['/feed', '/app.aot', '/feed', '/feed']);
    },
  );

  test(
    'withdrawal during patch fetch prevents even the approval callback',
    () async {
      await start();
      onPatch = () async {
        wire = await sign(sequence: 2, rollout: 0);
      };
      expect(await deliver(), AotDelivery.changed);
      expect(approvals, isEmpty);
      expect(hits, ['/feed', '/app.aot', '/feed']);
    },
  );

  test('a new sequence at the same version invalidates approval', () async {
    await start(mac: true);
    approve = () async {
      wire = await sign(sequence: 2);
      return true;
    };
    expect(await deliver(), AotDelivery.changed);
    expect(nativeCalls, 0);
    expect(approvals, hasLength(1));
  });

  for (final mac in [false, true]) {
    test('cancel releases a blocked fallback approval, mac=$mac', () async {
      await start(mac: mac);
      final entered = Completer<void>();
      final answer = Completer<bool>();
      approve = () {
        entered.complete();
        return answer.future;
      };
      final delivery = deliver();
      await entered.future;
      kit.cancel();
      await expectLater(
        delivery.timeout(const Duration(seconds: 2)),
        throwsA(isA<http.RequestAbortedException>()),
      );
      expect(kit.lastEvent!.phase, Phase.cancelled);
      final replacement = await kit.check();
      expect(replacement, isNotNull);
      if (mac) {
        answer.complete(true);
      } else {
        answer.completeError(StateError('Prompt no longer mounted'));
      }
      await Future<void>.delayed(Duration.zero);
      expect(nativeCalls, 0);
      expect(stageCalls, 0);
      expect(hits, ['/feed', '/app.aot', '/feed', '/feed']);
      expect(kit.lastEvent!.update, same(replacement));
    });
  }

  test(
    'cancel during consent cannot be cleared by a follow-up check',
    () async {
      await start();
      approve = () {
        kit.cancel();
        return true;
      };
      await expectLater(
        deliver(),
        throwsA(isA<http.RequestAbortedException>()),
      );
      expect(hits, ['/feed', '/app.aot', '/feed']);
      expect(kit.lastEvent!.phase, Phase.cancelled);
    },
  );

  test(
    'never fall back after corruption, denied access, or runner dispatch',
    () async {
      await start();
      await expectLater(deliver(running: '1.2.0'), throwsFormatException);
      await expectLater(deliver(running: '1.3.0'), throwsFormatException);
      expect(hits, ['/feed']);
      response = http.Response('wrong', 200);
      await expectLater(deliver(), throwsFormatException);
      response = http.Response('', 403);
      await expectLater(deliver(), throwsA(isA<HttpException>()));
      response = http.Response.bytes(patch, 200);
      await expectLater(
        deliver(stage: (_) async => throw TimeoutException('runner')),
        throwsA(isA<TimeoutException>()),
      );
      expect(approvals, isEmpty);
      expect(hits, ['/feed', '/app.aot', '/app.aot', '/app.aot']);
    },
  );
}
