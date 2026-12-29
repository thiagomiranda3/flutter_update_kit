// Exercise the public API against an in-memory release server and real disk.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/desktop.dart';
import 'package:flutter_update_kit/diagnostics.dart';
import 'package:flutter_update_kit/eval.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/logic.dart';
import 'package:flutter_update_kit/pack.dart';
import 'package:flutter_update_kit/platform_updates.dart';
import 'package:flutter_update_kit/preflight.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late SimpleKeyPair key;
  late String public;
  late Directory dir;
  late UpdateKit kit;
  late Map<String, List<int>> server;
  late List<String> hits;
  const base = 'https://github.com/example/app/releases/latest/download/';
  UpdateKit host({
    String abi = 'A',
    String target = 'macos-arm64',
    String channel = 'stable',
    int cohort = 0,
    int minimumSequence = 0,
    int retries = 2,
    List<Uri> mirrors = const [],
    bool recheckInstallers = false,
    Future<int> Function(Directory)? freeBytes,
    int reserveBytes = 0,
    http.Client? client,
  }) {
    final instance = UpdateKit(
      app: 'demo',
      channel: channel,
      target: target,
      current: '1.0.0',
      abi: abi,
      feed: Uri.parse('${base}update.json'),
      storage: dir,
      publicKey: public,
      cohort: cohort,
      minimumSequence: minimumSequence,
      retries: retries,
      mirrors: mirrors,
      recheckInstallers: recheckInstallers,
      freeBytes: freeBytes,
      reserveBytes: reserveBytes,
      client:
          client ??
          MockClient((r) async {
            expect(r.url.toString(), startsWith(base));
            final name = r.url.pathSegments.last;
            hits.add(name);
            return http.Response.bytes(
              server[name] ?? [],
              server.containsKey(name) ? 200 : 404,
            );
          }),
    );
    addTearDown(instance.dispose);
    return instance;
  }

  Future<void> publish(
    String version, {
    String? installer,
    String target = 'macos-arm64',
    List<int>? bytes,
    int rollout = 100,
    String app = 'demo',
    bool sparkle = false,
    String channel = 'stable',
    KeyPair? signer,
  }) async {
    Future<Artifact> put(String name, List<int> data) async {
      server[name] = data;
      return Artifact.fromFile(
        await File('${dir.path}/$name').writeAsBytes(data),
      );
    }

    final release = Release(
      app: app,
      channel: channel,
      version: version,
      target: target,
      abi: 'A',
      rollout: rollout,
      module: await put('main.evc', bytes ?? utf8.encode(version)),
      sparkle: sparkle,
      installer: installer == null ? null : await put(installer, [1, 2, 3]),
    );
    server['update.json'] = utf8.encode(await release.sign(signer ?? key));
  }

  Future<void> stage(UpdateKit k) async => k.download((await k.check())!);
  Future<String?> boot(UpdateKit k) async => (await k.boot(utf8.decode))?.value;
  setUp(() async {
    key = await Ed25519().newKeyPair();
    public = base64Encode((await key.extractPublicKey()).bytes);
    dir = await Directory.systemTemp.createTemp('updates-');
    addTearDown(() => dir.delete(recursive: true));
    server = {};
    hits = [];
    kit = host();
  });

  test('activate, re-open offline, reject replay and recover after a crashed trial', () async {
    expect(await boot(kit), isNull);
    await publish('1.2.0');
    await stage(kit);
    expect(await boot(kit), '1.2.0');
    await kit.confirm();
    expect(await kit.check(), isNull);
    await publish('1.1.0');
    expect(await kit.check(), isNull);
    await publish('1.3.0', sparkle: true);
    await stage(kit);
    expect(await boot(kit), '1.3.0');
    final next = host();
    expect(await boot(next), '1.2.0');
    expect((await next.check())!.kind, UpdateKind.sparkle);
    server.clear();
    expect(await boot(host()), '1.2.0');
  });

  test('offline rollback preserves the floor and requires an exact active selection', () async {
    await publish('1.1.0');
    await stage(kit);
    expect(await boot(kit), '1.1.0');
    final trial = (await kit.recoveryStatus()).trial!;
    await expectLater(kit.rollbackModule(trial), throwsStateError);
    await kit.confirm();
    final first = (await kit.recoveryStatus()).active!;
    await publish('1.2.0');
    await stage(kit);
    final pending = (await kit.recoveryStatus()).pending!;
    await expectLater(kit.rollbackModule(first), throwsStateError);
    await expectLater(kit.discardStaged(first), throwsStateError);
    await kit.discardStaged(pending);
    expect(await boot(kit), '1.1.0');
    await stage(kit);
    expect(await boot(kit), '1.2.0');
    await kit.confirm();
    await expectLater(kit.rollbackModule(first), throwsStateError);
    final snapshot = await kit.recoveryStatus();
    expect(snapshot.previous!.version, '1.1.0');
    final requests = hits.length;
    await kit.rollbackModule(snapshot.active!);
    final restored = host();
    expect(await boot(restored), '1.1.0');
    expect((await restored.recoveryStatus()).floor, '1.2.0');
    expect(hits.length, requests);
    expect(await restored.check(), isNull);
    await restored.rollbackModule(first);
    expect(await boot(host()), isNull);
    await publish('1.3.0');
    expect((await restored.check())!.release.version, '1.3.0');
  });

  test('cumulative withdrawals reach an offline client without an artifact download', () async {
    await publish('1.1.0');
    await stage(kit);
    await boot(kit);
    await kit.confirm();
    expect(await kit.revokedVersions(), isEmpty);
    await publish('1.2.0');
    final release = await Release.verify(
      utf8.decode(server['update.json']!),
      await key.extractPublicKey(),
    );
    final old = release.withRevocations(versions: {'1.1.0'}, nextSequence: 1);
    server['update.json'] = utf8.encode(await old.sign(key));
    expect((await kit.check())!.release.rollout, 100);
    expect(await kit.revokedVersions(), {'1.1.0'});
    expect(await boot(kit), isNull);
    final paused = old.withRevocations(versions: {'1.2.0'}, nextSequence: 2);
    expect(paused.rollout, 0);
    expect(paused.revoked, {'1.1.0', '1.2.0'});
    server['update.json'] = utf8.encode(await paused.sign(key));
    expect(await kit.check(), isNull);
    final count = hits.length;
    server.clear();
    final cached = await host().revokedVersions();
    expect(cached, paused.revoked);
    expect(() => cached.clear(), throwsUnsupportedError);
    expect(hits.length, count);
    expect(hits.where((name) => name == 'main.evc'), hasLength(1));
    expect(
      () => old.withRevocations(versions: {'1.2.0'}, nextSequence: 1),
      throwsFormatException,
    );
    expect(
      () => old.withRevocations(versions: {'1.1.0'}, nextSequence: 2),
      throwsFormatException,
    );
  });

  test('withdrawn or modified trials cannot be confirmed', () async {
    await publish('1.2.0');
    await stage(kit);
    await boot(kit);
    final module = (await kit.recoveryStatus()).trial!.module!;
    final withdrawn = Release(
      app: 'demo',
      target: 'macos-arm64',
      channel: 'stable',
      abi: 'A',
      version: '1.2.0',
      module: module,
      sequence: 4,
      revoked: {'1.2.0'},
    );
    server['update.json'] = utf8.encode(await withdrawn.sign(key));
    expect(await kit.check(), isNull);
    await expectLater(kit.confirm(), throwsFormatException);
    await kit.reject();
    expect(await boot(host()), isNull);
  });

  test(
    'a damaged trial stays unconfirmed even after a successful boot',
    () async {
      await publish('1.2.0');
      await stage(kit);
      expect(await boot(kit), '1.2.0');
      final file = dir
          .listSync(recursive: true)
          .whereType<File>()
          .singleWhere(
            (item) =>
                item.parent.path != dir.path && item.path.endsWith('.evc'),
          );
      await file.writeAsString('1.2.1');
      await expectLater(kit.confirm(), throwsFormatException);
      await kit.reject();
      expect((await kit.recoveryStatus()).active, isNull);
      expect(await boot(host()), isNull);
    },
  );

  for (final automatic in [true, false]) {
    test(
      'a second exit cannot bypass the save decision (auto=$automatic)',
      () async {
        const target = 'windows-x64';
        final installer = host(abi: 'native', target: target);
        final saving = Completer<void>();
        final veto = Completer<bool>();
        var saves = 0;
        final updater = AutoUpdater(
          installer,
          autoInstallOnAppQuit: automatic,
          prepareToQuit: () async {
            saves++;
            saving.complete();
            return veto.future;
          },
          quit: () async => fail('Unexpected quit'),
        );
        expect(await updater.quitAndInstall(restart: false), isFalse);
        expect(await updater.onExitRequested(), isTrue);
        await publish('2.0.0', target: target, installer: 'app.exe');
        await stage(installer);
        final release = (await installer.pendingInstaller())!;
        final first = updater.quitAndInstall(expected: release, restart: false);
        await saving.future;
        expect(
          updater.quitAndInstall(expected: release, restart: false),
          same(first),
        );
        expect(await updater.quitAndInstall(expected: release), isFalse);
        expect(await updater.onExitRequested(), isFalse);
        veto.complete(false);
        expect(await first, isFalse);
        expect(saves, 1);
      },
    );
  }

  for (final automatic in [true, false]) {
    test(
      'cancel while saving vetoes the pending install (auto=$automatic)',
      () async {
        const target = 'windows-x64';
        final installer = host(abi: 'native', target: target);
        await publish('2.0.0', target: target, installer: 'app.exe');
        await stage(installer);
        final saving = Completer<void>();
        final resume = Completer<void>();
        var attempts = 0;
        final updater = AutoUpdater(
          installer,
          autoInstallOnAppQuit: true,
          prepareToQuit: () async {
            if (++attempts > 1) return false;
            saving.complete();
            await resume.future;
            // A separate operation here resets the operation-local cancel flag.
            expect(await installer.pendingInstaller(), isNotNull);
            return true;
          },
          quit: () async => fail('Cancelled install'),
        );
        final first = automatic
            ? updater.onExitRequested()
            : updater.quitAndInstall();
        await saving.future;
        updater.cancel();
        resume.complete();
        expect(await first, isFalse);
        expect((await installer.pendingInstaller())?.version, '2.0.0');
        expect(await updater.quitAndInstall(), isFalse);
        expect(attempts, 2);
      },
    );
  }

  test('cancel a queued check while a native handoff is pending', () async {
    await publish('2.0.0', sparkle: true);
    final finish = Completer<void>();
    final updater = AutoUpdater(
      host(abi: 'native'),
      autoDownload: false,
      prepareToQuit: () async => false,
      quit: () async {},
      onSparkle: (_) => finish.future,
    );
    await updater.checkForUpdates();
    final handoff = updater.downloadUpdate();
    final cancelled = expectLater(
      updater.checkForUpdates(),
      throwsA(isA<http.RequestAbortedException>()),
    );
    updater.cancel();
    finish.complete();
    await handoff;
    await cancelled;
    expect(hits, ['update.json']);
  });

  test(
    'normal exit and restart requests cannot share an empty install',
    () async {
      final updater = AutoUpdater(
        kit,
        autoInstallOnAppQuit: true,
        prepareToQuit: () async => fail('No staged installer'),
        quit: () async => fail('Unexpected quit'),
      );
      final normal = updater.onExitRequested();
      expect(updater.onExitRequested(), same(normal));
      expect(await updater.quitAndInstall(), isFalse);
      expect(await normal, isTrue);
    },
  );

  test(
    'a metered connection defers the file but keeps manual download available',
    () async {
      await publish('2.0.0');
      final session = await FlutterUpdateKit.initialize(
        kit: kit,
        prepareToQuit: () async => fail('Unexpected exit'),
        quit: () async => fail('Unexpected quit'),
        checkInterval: null,
        allowAutoDownload: (offer) async => offer.artifact!.size < 5,
      );
      addTearDown(session.close);
      expect(hits, ['update.json']);
      expect(session.updater.available?.release.version, '2.0.0');
      await session.updater.downloadUpdate();
      expect(hits, ['update.json', 'main.evc']);
    },
  );

  for (final limit in [0, 4, 5]) {
    test(
      'automatic budget defers without failing the offer at $limit bytes',
      () async {
        await publish('2.0.0');
        final session = await FlutterUpdateKit.initialize(
          kit: kit,
          prepareToQuit: () async => false,
          quit: () async {},
          checkInterval: null,
          maxAutoDownloadBytes: limit,
          onError: (error) => fail('$error'),
        );
        addTearDown(session.close);
        expect(session.updater.available?.release.version, '2.0.0');
        expect(hits, ['update.json', if (limit == 5) 'main.evc']);
        expect(
          kit.lastEvent?.phase,
          limit == 5 ? Phase.ready : Phase.available,
        );
        if (limit < 5) {
          await expectLater(
            session.updater.downloadUpdate(maxTransferBytes: 4),
            throwsA(isA<TransferLimitException>()),
          );
          await session.updater.downloadUpdate();
        }
        expect(hits, ['update.json', 'main.evc']);
        expect(await boot(kit), '2.0.0');
      },
    );
  }

  for (final mode in ['automatic', 'explicit', 'cancel']) {
    test('automatic planning shares local inspection with $mode', () async {
      final bytes = Uint8List(ContentChunk.minimum);
      final name = 'app.AppImage';
      final seed = _WaitingSeed(
        (await File('${dir.path}/prior').writeAsBytes(bytes)).path,
      );
      server[name] = bytes;
      server['update.json'] = utf8.encode(
        await Release(
          app: 'demo',
          channel: 'stable',
          target: 'linux-x64',
          version: '2.0.0',
          installer: await Artifact.fromFile(
            await File('${dir.path}/$name').writeAsBytes(bytes),
            fastCdc: true,
          ),
        ).sign(key),
      );
      final client = host(target: 'linux-x64');
      final updater = AutoUpdater(
        client,
        prepareToQuit: () async => false,
        quit: () async {},
        maxAutoDownloadBytes: 0,
      );
      final check = updater.checkForUpdates(reuseFrom: seed);
      await seed.reading.future;
      final explicit = mode == 'automatic' ? null : updater.downloadUpdate();
      if (mode == 'cancel') updater.cancel();
      seed.resume.complete();
      if (mode == 'cancel') {
        await Future.wait([
          for (final pending in <Future<dynamic>>[check, explicit!])
            expectLater(pending, throwsA(isA<http.RequestAbortedException>())),
        ]);
        expect(await client.pendingInstaller(), isNull);
      } else {
        await check;
        await explicit;
        expect((await client.pendingInstaller())?.version, '2.0.0');
      }
      expect(hits, ['update.json', if (mode == 'explicit') name]);
    });
  }

  test('a payload allowance leaves Sparkle for explicit approval', () async {
    await publish('2.0.0', sparkle: true);
    var launches = 0;
    final updater = AutoUpdater(
      host(abi: 'native'),
      prepareToQuit: () async => false,
      quit: () async {},
      maxAutoDownloadBytes: 1024,
      onSparkle: (_) async {
        launches++;
      },
    );
    expect((await updater.checkForUpdates())?.kind, UpdateKind.sparkle);
    expect(launches, 0);
    await expectLater(
      updater.downloadUpdate(maxTransferBytes: 1),
      throwsArgumentError,
    );
    await updater.downloadUpdate();
    expect(launches, 1);
  });

  test(
    'immediate cancellation prevents a queued check and allows a retry',
    () async {
      await publish('2.0.0');
      final updater = AutoUpdater(
        kit,
        prepareToQuit: () async => false,
        quit: () async {},
      );
      final attempt = updater.checkForUpdates();
      updater.cancel();
      await expectLater(attempt, throwsA(isA<http.RequestAbortedException>()));
      expect(kit.lastEvent?.phase, Phase.cancelled);
      expect(hits, isEmpty);
      await updater.checkForUpdates();
      expect(hits, ['update.json', 'main.evc']);
    },
  );

  for (final sparkle in [false, true]) {
    test(
      'cancel on the offer prevents automatic handoff (sparkle=$sparkle)',
      () async {
        await publish('2.0.0', sparkle: sparkle);
        final updater = AutoUpdater(
          sparkle ? host(abi: 'native') : kit,
          prepareToQuit: () async => false,
          quit: () async {},
          onSparkle: (_) async => fail('Cancelled Sparkle handoff'),
        );
        final sub = updater.events.listen((event) {
          if (event.phase == Phase.available) updater.cancel();
        });
        addTearDown(sub.cancel);
        await updater.checkForUpdates();
        expect(hits, ['update.json']);
        expect(
          updater.available!.kind,
          sparkle ? UpdateKind.sparkle : UpdateKind.module,
        );
      },
    );
  }

  test(
    'an explicit request from the available event takes precedence',
    () async {
      await publish('2.0.0', sparkle: true);
      final started = Completer<void>();
      final finish = Completer<void>();
      var dispatches = 0;
      final updater = AutoUpdater(
        host(abi: 'native'),
        prepareToQuit: () async => false,
        quit: () async {},
        allowAutoDownload: (_) => fail('Manual request already in progress'),
        onSparkle: (_) async {
          dispatches++;
          started.complete();
          await finish.future;
        },
      );
      final sub = updater.events.listen((event) {
        if (event.phase == Phase.available) unawaited(updater.downloadUpdate());
      });
      addTearDown(sub.cancel);
      final check = updater.checkForUpdates();
      await started.future.timeout(const Duration(seconds: 2));
      finish.complete();
      await check;
      expect(dispatches, 1);
      expect(hits, ['update.json']);
    },
  );

  test(
    'a timed out transfer decision cannot start a late automatic download',
    () async {
      await publish('2.0.0');
      final pending = Completer<bool>();
      var deciding = false;
      final updater = AutoUpdater(
        kit,
        prepareToQuit: () async => false,
        quit: () async {},
        allowAutoDownload: (_) {
          deciding = true;
          return pending.future;
        },
      );
      await runZoned(
        () async {
          await expectLater(
            updater.checkForUpdates(),
            throwsA(isA<TimeoutException>()),
          );
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) =>
              parent.createTimer(
                zone,
                deciding && duration == kit.timeout ? Duration.zero : duration,
                callback,
              ),
        ),
      );
      pending.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(hits, ['update.json']);
      await updater.downloadUpdate();
      expect(hits, ['update.json', 'main.evc']);
    },
  );

  for (final action in ['allow', 'cancel', 'dispose', 'manual', 'error']) {
    test('automatic transfer while awaiting host policy: $action', () async {
      await publish('2.0.0');
      final pending = Completer<bool>();
      final asked = Completer<void>();
      final updater = AutoUpdater(
        kit,
        prepareToQuit: () async => fail('Unexpected exit'),
        quit: () async => fail('Unexpected quit'),
        allowAutoDownload: (offer) {
          asked.complete();
          return pending.future;
        },
      );
      final check = updater.checkForUpdates();
      await asked.future;
      expect(updater.checkForUpdates(), same(check));
      expect(hits, ['update.json']);
      if (action == 'error') {
        pending.completeError(StateError('Network status unavailable'));
        await expectLater(check, throwsStateError);
        expect(hits, ['update.json']);
        return;
      }
      if (action == 'allow') pending.complete(true);
      if (action == 'cancel') updater.cancel();
      if (action == 'dispose') kit.dispose();
      if (action == 'manual') await updater.downloadUpdate();
      await check.timeout(const Duration(seconds: 2));
      if (!pending.isCompleted) pending.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(hits, [
        'update.json',
        if (action == 'allow' || action == 'manual') 'main.evc',
      ]);
    });
  }

  test('scheduled limit defers to a manual download without failing', () async {
    await publish('2.0.0');
    expect(() => kit.schedule(maxAutoDownloadBytes: -1), throwsArgumentError);
    final scheduled = Completer<void>();
    runZoned(
      () => kit.schedule(autoDownload: true, maxAutoDownloadBytes: 4),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          if (duration == const Duration(hours: 6)) scheduled.complete();
          return parent.createTimer(zone, duration, callback);
        },
      ),
    );
    await scheduled.future.timeout(const Duration(seconds: 5));
    kit.stop();
    expect(kit.lastEvent?.phase, Phase.available);
    expect(hits, ['update.json']);
    await kit.download(kit.lastEvent!.update!);
    expect(await boot(kit), '2.0.0');
  });

  for (final replace in [true, false]) {
    test(
      'scheduled reconstruction honors replacement=$replace during planning',
      () async {
        final bytes = Uint8List(ContentChunk.minimum);
        final seed = _WaitingSeed(
          (await File('${dir.path}/prior').writeAsBytes(bytes)).path,
        );
        server['update.json'] = utf8.encode(
          await Release(
            app: 'demo',
            channel: 'stable',
            target: 'linux-x64',
            version: '2.0.0',
            installer: await Artifact.fromFile(
              await File('${dir.path}/app.AppImage').writeAsBytes(bytes),
              fastCdc: true,
            ),
          ).sign(key),
        );
        final scheduled = host(target: 'linux-x64');
        final ready = replace
            ? null
            : scheduled.events.firstWhere((e) => e.phase == Phase.ready);
        scheduled.schedule(
          autoDownload: true,
          maxAutoDownloadBytes: 0,
          reuseFrom: seed,
        );
        await seed.reading.future.timeout(const Duration(seconds: 5));
        if (replace) scheduled.schedule(immediately: false);
        seed.resume.complete();
        if (ready != null) await ready.timeout(const Duration(seconds: 5));
        // Wait for the pending inspection or transfer to release its operation lock.
        Future<RecoveryStatus> idle() async {
          while (true) {
            try {
              return await scheduled.recoveryStatus();
            } on StateError {
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
          }
        }

        await idle().timeout(const Duration(seconds: 5));
        scheduled.stop();
        expect(hits, ['update.json']);
        expect(
          scheduled.lastEvent?.phase,
          replace ? Phase.available : Phase.ready,
        );
        expect(
          await scheduled.pendingInstaller(),
          replace ? isNull : isNotNull,
        );
      },
    );
  }

  for (final replace in [true, false]) {
    test(
      'a stopped schedule cannot start a late automatic download (replace=$replace)',
      () async {
        await publish('2.0.0');
        final requested = Completer<void>();
        final metadata = Completer<http.Response>();
        final scheduled = host(
          client: MockClient((request) async {
            hits.add(request.url.pathSegments.last);
            if (!requested.isCompleted) requested.complete();
            return metadata.future;
          }),
        );
        final checked = scheduled.events.firstWhere(
          (event) => event.phase == Phase.available,
        );
        scheduled.schedule(autoDownload: true);
        await requested.future;
        if (replace) {
          scheduled.schedule(immediately: false);
        } else {
          scheduled.stop();
        }
        metadata.complete(http.Response.bytes(server['update.json']!, 200));
        await checked;
        await Future<void>.delayed(Duration.zero);
        expect(hits, ['update.json']);
        expect(scheduled.lastEvent?.phase, Phase.available);
        expect(await scheduled.pendingInstaller(), isNull);
        scheduled.stop();
      },
    );
  }

  test(
    'reject sub-millisecond polling that would spin without a delay',
    () async {
      const short = Duration(microseconds: 999);
      expect(() => kit.schedule(every: short), throwsStateError);
      await expectLater(
        FlutterUpdateKit.initialize(
          kit: kit,
          checkInterval: short,
          prepareToQuit: () async => false,
          quit: () async {},
        ),
        throwsArgumentError,
      );
      expect(hits, isEmpty);
    },
  );

  test('renewed installer policy cannot reuse earlier approval', () async {
    const target = 'windows-x64';
    final installer = host(abi: 'native', target: target);
    await publish('2.0.0', target: target, installer: 'app.exe');
    await stage(installer);
    final approved = (await installer.pendingInstaller())!;
    var prepares = 0;
    final updater = AutoUpdater(
      installer,
      autoDownload: false,
      prepareToQuit: () async {
        prepares++;
        return false;
      },
      quit: () async => fail('Must not quit'),
    );
    // Identical version and payload with a different rollout.
    await publish('2.0.0', target: target, installer: 'app.exe', rollout: 90);
    await stage(installer);
    await expectLater(installer.discardStaged(approved), throwsStateError);
    await expectLater(
      updater.quitAndInstall(expected: approved),
      throwsStateError,
    );
    expect(prepares, 0);
    final fresh = (await installer.pendingInstaller())!;
    expect(fresh.rollout, 90);
    final normal = updater.quitAndInstall(expected: fresh);
    expect(await updater.quitAndInstall(expected: approved), isFalse);
    expect(await normal, isFalse);
    expect(prepares, 1);
  });

  test(
    'rejects a replacement during prepareToQuit before native trust UI',
    () async {
      const target = 'windows-x64';
      var trust = 0;
      final installer = UpdateKit(
        app: 'demo',
        target: target,
        channel: 'stable',
        abi: 'native',
        current: '1.0.0',
        storage: dir,
        publicKey: public,
        cohort: 0,
        feed: Uri.parse('${base}update.json'),
        installerTrust: (_) async {
          trust++;
          return false;
        },
        client: MockClient(
          (r) async =>
              http.Response.bytes(server[r.url.pathSegments.last]!, 200),
        ),
      );
      addTearDown(installer.dispose);
      await publish('2.0.0', target: target, installer: 'app.exe');
      await stage(installer);
      final updater = AutoUpdater(
        installer,
        prepareToQuit: () async {
          await publish('2.0.0', target: target, installer: 'other.exe');
          await stage(installer);
          return true;
        },
        quit: () async => fail('Must not quit'),
      );
      await expectLater(updater.quitAndInstall(), throwsStateError);
      expect(trust, 0);
      expect(
        (await installer.pendingInstaller())?.installer?.name,
        'other.exe',
      );
    },
  );

  test(
    'a recheck of the same version invalidates the displayed offer',
    () async {
      const target = 'windows-x64';
      await publish('2.0.0', target: target, installer: 'app.exe');
      final installer = host(abi: 'native', target: target);
      final updater = AutoUpdater(
        installer,
        autoDownload: false,
        prepareToQuit: () async => false,
        quit: () async => fail('Must not quit'),
      );
      final driver = InstallerDriver(updater);
      final offer = (await driver.check())!;
      await publish('2.0.0', target: target, installer: 'other.exe');
      await updater.checkForUpdates();
      await expectLater(driver.apply(offer, immediate: true), throwsStateError);
      expect(await installer.pendingInstaller(), isNull);
      expect(hits, ['update.json', 'update.json']);
    },
  );

  test('online installer approval requires the same signed release before any transfer', () async {
    const target = 'windows-x64';
    final desktop = host(
      target: target,
      abi: 'native',
      recheckInstallers: true,
    );
    await publish('2.0.0', target: target, installer: 'old.exe');
    final approved = (await desktop.check())!;
    await publish('2.0.0', target: target, installer: 'other.exe');
    await expectLater(desktop.download(approved), throwsStateError);
    expect(hits, ['update.json', 'update.json']);
    expect(await desktop.pendingInstaller(), isNull);
    await stage(desktop);
    expect(hits.last, 'other.exe');
    expect((await desktop.pendingInstaller())!.installer!.name, 'other.exe');
  });

  test('withdrawal during the save hook cancels desktop handoff and preserves the staged copy', () async {
    const target = 'windows-x64';
    final desktop = host(
      target: target,
      abi: 'native',
      recheckInstallers: true,
    );
    await publish('2.0.0', target: target, installer: 'app.exe');
    final updater = AutoUpdater(
      desktop,
      autoDownload: false,
      prepareToQuit: () async {
        await publish(
          '2.0.0',
          target: target,
          installer: 'app.exe',
          rollout: 0,
        );
        return true;
      },
      quit: () async => fail('Unexpected quit'),
    );
    final driver = InstallerDriver(updater);
    final shown = (await driver.check())!;
    await expectLater(driver.apply(shown, immediate: false), throwsStateError);
    expect(hits, ['update.json', 'update.json', 'app.exe', 'update.json']);
    expect((await desktop.recoveryStatus()).installer!.version, '2.0.0');
    expect(desktop.lastEvent!.phase, Phase.failed);
  });

  test(
    'online handoff refuses changed bytes after the final policy check',
    () async {
      const target = 'windows-x64';
      var corrupt = false;
      final desktop = host(
        target: target,
        abi: 'native',
        recheckInstallers: true,
        client: MockClient((req) async {
          final name = req.url.pathSegments.last;
          if (corrupt && name == 'update.json') {
            final file = await dir
                .list(recursive: true)
                .where(
                  (e) =>
                      e is File &&
                      e.path.endsWith('.exe') &&
                      e.parent.path != dir.path,
                )
                .single;
            await (file as File).writeAsBytes([4, 5, 6]);
          }
          return http.Response.bytes(server[name]!, 200);
        }),
      );
      await publish('2.0.0', target: target, installer: 'app.exe');
      await stage(desktop);
      corrupt = true;
      await expectLater(desktop.launchInstaller(), throwsFormatException);
      expect(desktop.lastEvent!.phase, Phase.failed);
    },
  );

  test('discard a staged installer without launching it', () async {
    final installer = host(abi: 'native', target: 'windows-x64');
    await publish('2.0.0', target: 'windows-x64', installer: 'app.exe');
    await stage(installer);
    final release = (await installer.recoveryStatus()).installer!;
    await installer.discardStaged(release);
    expect(await installer.pendingInstaller(), isNull);
    await expectLater(installer.discardStaged(release), throwsStateError);
  });

  test(
    'previous confirmed release survives corruption, then host fallback',
    () async {
      for (final version in ['2.0.0', '3.0.0']) {
        await publish(version);
        await stage(kit);
        expect(await boot(kit), version);
        await kit.confirm();
      }
      final files = dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.parent.path != dir.path && f.path.endsWith('.evc'));
      await files
          .singleWhere((f) => f.readAsStringSync() == '3.0.0')
          .writeAsString('3.0.1');
      expect(await boot(host()), '2.0.0');
      await files
          .singleWhere((f) => f.readAsStringSync() == '2.0.0')
          .writeAsString('2.0.1');
      expect(await boot(host()), isNull);
    },
  );

  test('wrong signer, app, channel and platform never fetch assets', () async {
    await publish('2.0.0', signer: await Ed25519().newKeyPair());
    await expectLater(kit.check(), throwsFormatException);
    await publish('2.0.0', app: 'wrong');
    await expectLater(kit.check(), throwsFormatException);
    await publish('2.0.0');
    await expectLater(host(channel: 'beta').check(), throwsFormatException);
    await expectLater(
      host(target: 'windows-x64').check(),
      throwsFormatException,
    );
    expect(hits, everyElement('update.json'));
  });

  test(
    'signed metadata cannot be modified or mixed with another payload',
    () async {
      await publish('2.0.0');
      final offer = (await kit.check())!;
      final outer = jsonDecode(utf8.decode(server['update.json']!));
      outer['data'] = base64Encode(utf8.encode('{}'));
      server['update.json'] = utf8.encode(jsonEncode(outer));
      await expectLater(kit.check(), throwsFormatException);
      server['main.evc'] = utf8.encode('9.0.0');
      await expectLater(kit.download(offer), throwsFormatException);
      expect(await boot(kit), isNull);
      expect(
        dir.listSync(recursive: true).where((e) => e.path.endsWith('.part')),
        isEmpty,
      );
    },
  );

  test('rollout, exact-version skip, manual check, incompatible ABI and prerelease', () async {
    await publish('2.0.0', rollout: 10);
    expect(await host(cohort: 10).check(manual: true), isNull);
    await kit.skip('2.0.0');
    expect(await kit.check(), isNull);
    expect(await kit.check(manual: true), isNotNull);
    expect(await host(abi: 'B').check(), isNull);
    await publish('2.0.1', sparkle: true);
    expect((await kit.check())!.kind, UpdateKind.module);
    expect((await host(abi: 'B').check())!.kind, UpdateKind.sparkle);
    await publish('2.1.0-beta.2', channel: 'beta');
    expect(await host(channel: 'beta').check(), isNotNull);
    await expectLater(publish('2.1.0-beta.2'), throwsFormatException);
  });

  test(
    'trial rejection, decoder failure, stale stage and concurrent activation',
    () async {
      await publish('2.0.0');
      final stale = (await kit.check())!;
      await publish('2.1.0');
      await stage(kit);
      await expectLater(kit.download(stale), throwsFormatException);
      expect(await boot(kit), '2.1.0');
      await expectLater(boot(kit), throwsStateError);
      await kit.reject();
      expect(await kit.check(), isNull);
      await publish('2.2.0');
      await stage(kit);
      expect(await kit.boot<String>((_) => throw FormatException()), isNull);
      expect(await boot(kit), isNull);
    },
  );

  for (final changed in [false, true]) {
    test(
      'desktop pause requires a fresh matching feed before resume (changed=$changed)',
      () async {
        const target = 'windows-x64';
        await publish('2.0.0', target: target, installer: 'test.exe');
        final stalled = StreamController<List<int>>();
        addTearDown(() => unawaited(stalled.close()));
        var prepares = 0;
        final ranges = <String?>[];
        final client = host(
          abi: 'B',
          target: target,
          recheckInstallers: true,
          client: MockClient.streaming((request, _) async {
            final name = request.url.pathSegments.last;
            final bytes = server[name]!;
            if (name == 'update.json') {
              return http.StreamedResponse(Stream.value(bytes), 200);
            }
            ranges.add(request.headers['range']);
            if (ranges.length == 1) {
              stalled.add(bytes.sublist(0, 1));
              return http.StreamedResponse(
                stalled.stream,
                200,
                headers: {'etag': '"x"'},
              );
            }
            return http.StreamedResponse(
              Stream.value(bytes.sublist(1)),
              206,
              headers: {'etag': '"x"', 'content-range': 'bytes 1-2/3'},
            );
          }),
        );
        final updater = AutoUpdater(
          client,
          autoDownload: false,
          prepareToQuit: () async {
            prepares++;
            return false;
          },
          quit: () async => fail('Unexpected quit'),
        );
        final session = PlatformUpdates.withDriver(InstallerDriver(updater));
        addTearDown(session.dispose);
        final offer = (await session.check())!;
        final progress = session.progress.first;
        final transfer = session.apply(expected: offer);
        expect((await progress).bytes, 1);
        expect(session.status.fraction, closeTo(1 / 3, 0.001));
        expect(session.status.bytesPerSecond, isNotNull);
        expect(session.canPauseDownload, isTrue);
        expect(session.pauseDownload(), isTrue);
        expect(await transfer, isFalse);
        expect(prepares, 0);
        expect(session.canResumeDownload, isTrue);
        if (changed) {
          await publish('2.0.0', target: target, installer: 'replacement.exe');
          await expectLater(session.apply(expected: offer), throwsStateError);
          expect(ranges, [null]);
          expect(prepares, 0);
        } else {
          expect(await session.apply(expected: offer), isFalse);
          expect(prepares, 1);
          expect(ranges, [null, 'bytes=1-2']);
          expect((await client.pendingInstaller())!.version, '2.0.0');
        }
        expect(session.canResumeDownload, isFalse);
      },
    );
  }

  test(
    'desktop transfer can be cancelled, retried and vetoed before handoff',
    () async {
      const target = 'windows-x64';
      await publish('2.0.0', target: target, installer: 'test.exe');
      var prepares = 0;
      final kit = host(abi: 'B', target: target);
      final updater = AutoUpdater(
        kit,
        autoDownload: false,
        prepareToQuit: () async {
          prepares++;
          return false;
        },
        quit: () async => fail('Must not quit'),
      );
      final session = PlatformUpdates.withDriver(InstallerDriver(updater));
      addTearDown(session.dispose);
      final offer = (await session.check())!;
      final events = <StoreProgress>[];
      var stop = true;
      session.progress.listen((event) {
        events.add(event);
        if (stop && event.phase == 'downloading') {
          expect(session.cancelDownload(), isTrue);
          expect(session.cancelDownload(), isFalse);
        }
      });
      expect(await session.apply(expected: offer), isFalse);
      expect(prepares, 0);
      expect(await kit.pendingInstaller(), isNull);
      expect(events.single.bytes, 3);
      expect(events.single.total, 3);
      expect(session.canCancelDownload, isFalse);
      stop = false;
      expect(await session.apply(expected: offer), isFalse);
      expect(prepares, 1);
      expect((await kit.pendingInstaller())?.version, '2.0.0');
      expect(events.last.phase, 'staged');
      expect(session.status.pendingRestart, isTrue);
      expect(session.cancelDownload(), isFalse);
    },
  );

  for (final target in ['windows-x64', 'linux-x64']) {
    test(
      '$target restores and re-verifies the full installer without executing it',
      () async {
        final ext = target.startsWith('linux') ? 'AppImage' : 'exe';
        await publish('2.0.0', target: target, installer: 'setup.$ext');
        final k = host(abi: 'B', target: target);
        final events = <UpdateEvent>[];
        k.events.listen(events.add);
        await stage(k);
        final fresh = host(abi: 'B', target: target);
        expect((await fresh.pendingInstaller())!.version, '2.0.0');
        var approvals = 0;
        final updater = AutoUpdater(
          fresh,
          autoDownload: false,
          prepareToQuit: () async {
            approvals++;
            return false;
          },
          quit: () async => fail('Unexpected quit'),
        );
        final session = PlatformUpdates.withDriver(InstallerDriver(updater));
        addTearDown(session.dispose);
        hits.clear();
        final offer = (await session.check())!;
        expect(offer.phase, 'ready');
        expect(updater.available!.installerReady, isTrue);
        expect(await session.apply(expected: offer), isFalse);
        expect(approvals, 1);
        expect(hits, ['update.json']);
        expect(
          events.map((e) => e.phase),
          containsAllInOrder([
            Phase.checking,
            Phase.available,
            Phase.downloading,
            Phase.ready,
          ]),
        );
        await dir
            .listSync(recursive: true)
            .whereType<File>()
            .singleWhere(
              (f) => f.parent.path != dir.path && f.path.endsWith('.$ext'),
            )
            .writeAsBytes([1, 2, 4]);
        await expectLater(fresh.pendingInstaller(), throwsFormatException);
        await expectLater(
          session.apply(expected: offer),
          throwsFormatException,
        );
        expect(approvals, 1);
        expect((await session.check())?.phase, 'idle');
        expect(updater.available!.installerReady, isFalse);
        expect(await session.apply(), isFalse);
        expect(hits.last, 'setup.$ext');
        expect((await session.check())?.phase, 'ready');
        await publish('2.0.0', target: target, installer: 'revised.$ext');
        expect((await session.check())?.phase, 'idle');
      },
    );
  }
  test(
    'cancel, serialize, retry, report errors and reject oversized downloads',
    () async {
      final started = Completer<void>();
      final gate = Completer<void>();
      final slow = host(
        client: MockClient((r) async {
          started.complete();
          await gate.future;
          return http.Response('{}', 200);
        }),
      );
      final first = slow.check();
      await started.future;
      await expectLater(slow.check(), throwsStateError);
      slow.cancel();
      await expectLater(
        first.timeout(const Duration(seconds: 1)),
        throwsA(isA<http.RequestAbortedException>()),
      );
      gate.complete();
      await expectLater(kit.check(), throwsA(isA<HttpException>()));
      await publish('1.1.0');
      final offer = (await kit.check())!;
      server['main.evc'] = List.filled(100, 1);
      await expectLater(kit.download(offer), throwsA(isA<HttpException>()));
    },
  );

  test(
    'cancel a stalled body and retry without waiting for adapter cleanup',
    () async {
      await publish('2.0.0');
      final cleanup = Completer<void>();
      final stalled = StreamController<List<int>>(
        onCancel: () => cleanup.future,
      );
      addTearDown(() {
        cleanup.complete();
        unawaited(stalled.close());
      });
      var calls = 0;
      final client = MockClient.streaming((request, _) async {
        final name = request.url.pathSegments.last;
        if (name == 'main.evc' && ++calls == 1) {
          stalled.add([0]);
          return http.StreamedResponse(stalled.stream, 200);
        }
        return http.StreamedResponse(Stream.value(server[name]!), 200);
      });
      final updater = host(client: client);
      final offer = (await updater.check())!;
      final progress = updater.events.firstWhere(
        (event) => event.phase == Phase.downloading,
      );
      final active = updater.download(offer);
      await progress;
      await Future<void>.delayed(Duration.zero);
      updater.cancel();
      await expectLater(
        active.timeout(const Duration(seconds: 1)),
        throwsA(isA<http.RequestAbortedException>()),
      );
      expect(stalled.hasListener, isFalse);
      expect(updater.lastEvent?.phase, Phase.cancelled);
      expect((await updater.recoveryStatus()).pending, isNull);
      await updater.download(offer);
      expect(await boot(updater), '2.0.0');
      expect(calls, 2);
    },
  );

  for (final resume in [
    'resume',
    'changed',
    'space',
    'changedSpace',
    'unsupported',
    'cancel',
  ]) {
    test(
      'pause a full download across clients and verify the result ($resume)',
      () async {
        await publish('2.0.0');
        final body = StreamController<List<int>>();
        addTearDown(body.close);
        final ranges = <String?>[];
        final adapter = MockClient.streaming((request, _) async {
          final name = request.url.pathSegments.last;
          final bytes = server[name]!;
          if (name.endsWith('.json')) {
            return http.StreamedResponse(Stream.value(bytes), 200);
          }
          ranges.add(request.headers['range']);
          if (ranges.length == 1) {
            body.add(bytes.sublist(0, 2));
            return http.StreamedResponse(
              body.stream,
              200,
              headers: {
                'etag': resume == 'unsupported' ? 'W/"weak"' : '"file"',
              },
            );
          }
          if (ranges.last != null) {
            expect(request.headers['if-range'], '"file"');
            return http.StreamedResponse(
              Stream.value(bytes.sublist(2)),
              206,
              headers: {
                'etag': resume.startsWith('changed') ? '"new"' : '"file"',
                'content-range': 'bytes 2-4/5',
              },
            );
          }
          return http.StreamedResponse(Stream.value(bytes), 200);
        });
        final client = host(client: adapter);
        final updater = AutoUpdater(
          client,
          autoDownload: false,
          prepareToQuit: () async => false,
          quit: () async {},
        );
        expect(updater.pauseDownload(), isFalse);
        await updater.checkForUpdates();
        final progress = client.events.firstWhere(
          (event) => event.phase == Phase.downloading,
        );
        final active = updater.downloadUpdate();
        await progress;
        expect(updater.canPauseDownload, resume != 'unsupported');
        if (resume == 'unsupported' || resume == 'cancel') {
          if (resume == 'unsupported') expect(updater.pauseDownload(), isFalse);
          updater.cancel();
          await expectLater(
            active,
            throwsA(isA<http.RequestAbortedException>()),
          );
          expect((await client.downloadCacheUsage()).temporaryFiles, 0);
        } else {
          expect(updater.pauseDownload(), isTrue);
          expect(updater.pauseDownload(), isFalse);
          await expectLater(active, throwsA(isA<DownloadPaused>()));
          expect(client.lastEvent!.phase, Phase.cancelled);
          expect(client.lastEvent!.received, 2);
          expect(client.lastEvent!.transferred, 2);
          expect(updater.canResumeDownload, isTrue);
          expect((await client.downloadCacheUsage()).temporaryFiles, 2);
        }
        expect(body.hasListener, isFalse);
        var available = 102;
        final lowSpace = resume.toLowerCase().endsWith('space');
        final fresh = host(
          client: adapter,
          reserveBytes: lowSpace ? 100 : 0,
          freeBytes: lowSpace ? (_) async => available : null,
        );
        expect((await fresh.recoveryStatus()).pending, isNull);
        final restarted = AutoUpdater(
          fresh,
          autoDownload: false,
          prepareToQuit: () async => false,
          quit: () async {},
        );
        await restarted.checkForUpdates();
        final expectedPrefix = resume == 'unsupported' || resume == 'cancel'
            ? 0
            : 2;
        expect(restarted.resumableBytes, expectedPrefix);
        expect(restarted.canResumeDownload, expectedPrefix > 0);
        expect(fresh.lastEvent!.transferred, 0);
        final availableEvent = fresh.lastEvent!;
        expect(await fresh.estimateDownload(availableEvent.update!), (
          bytes: 5 - expectedPrefix,
          requests: 1,
          differential: expectedPrefix > 0,
        ));
        expect(fresh.lastEvent, same(availableEvent));
        expect(ranges, [null]);
        if (resume == 'resume') {
          await expectLater(
            fresh.download(availableEvent.update!, maxTransferBytes: 2),
            throwsA(isA<TransferLimitException>()),
          );
          expect((await fresh.downloadCacheUsage()).temporaryFiles, 2);
          expect(ranges, [null]);
        }
        if (lowSpace) {
          await expectLater(stage(fresh), throwsA(isA<FileSystemException>()));
          expect(ranges, [null]);
          expect((await fresh.downloadCacheUsage()).temporaryFiles, 2);
          available = 103;
          if (resume == 'changedSpace') {
            await expectLater(
              stage(fresh),
              throwsA(isA<FileSystemException>()),
            );
            expect(ranges, [null, 'bytes=2-4']);
            available = 105;
          }
        }
        await stage(fresh);
        expect(await boot(fresh), '2.0.0');
        expect(ranges, switch (resume) {
          'resume' || 'space' => [null, 'bytes=2-4'],
          'changed' || 'changedSpace' => [null, 'bytes=2-4', null],
          _ => [null, null],
        });
      },
    );
  }

  test('cancel while obtaining private feed access never dispatches the late token', () async {
    final started = Completer<void>();
    final token = Completer<String>();
    var calls = 0;
    final private = UpdateKit(
      app: 'demo',
      channel: 'stable',
      target: 'macos-arm64',
      current: '1.0.0',
      abi: 'A',
      feed: Uri.https('example.org', '/update.json'),
      storage: dir,
      publicKey: public,
      accessToken: () {
        if (!started.isCompleted) {
          started.complete();
          return token.future;
        }
        return Future.value('fresh');
      },
      client: MockClient((r) async {
        calls++;
        expect(r.headers['Authorization'], 'Bearer fresh');
        return http.Response.bytes(server['update.json']!, 200);
      }),
    );
    addTearDown(private.dispose);
    await publish('2.0.0');
    final checking = private.check();
    await started.future;
    private.cancel();
    await expectLater(
      checking.timeout(const Duration(seconds: 1)),
      throwsA(isA<http.RequestAbortedException>()),
    );
    expect((await private.check())?.release.version, '2.0.0');
    token.complete('late');
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);
  });

  for (final desktop in [true, false]) {
    test(
      'shutdown waits for trial rejection and presentation restoration, desktop=$desktop',
      () async {
        await publish('2.0.0');
        await stage(kit);
        final session = desktop
            ? await FlutterUpdateKit.initialize(
                kit: kit,
                immediately: false,
                prepareToQuit: () async => false,
                quit: () async {},
              )
            : null;
        Future<void> close() => session?.close() ?? kit.close();
        final presented = Completer<void>();
        final resume = Completer<void>();
        final restoring = Completer<void>();
        final restored = Completer<void>();
        final activation = expectLater(
          kit.activateModule(
            decode: utf8.decode,
            present: (_) async {
              presented.complete();
              await resume.future;
            },
            restore: () async {
              restoring.complete();
              await restored.future;
            },
          ),
          throwsA(isA<http.RequestAbortedException>()),
        );
        await presented.future;
        var done = false;
        final closing = close().then((_) => done = true);
        final again = close();
        await expectLater(kit.check(), throwsStateError);
        expect(done, isFalse);
        resume.complete();
        await restoring.future;
        expect(done, isFalse);
        restored.complete();
        await again;
        await closing;
        await activation;
        expect(done, isTrue);
        final reopened = host();
        final status = await reopened.recoveryStatus();
        expect(status.trial, isNull);
        expect(status.active, isNull);
        expect(status.pending, isNull);
        expect(await boot(reopened), isNull);
      },
    );
  }

  test('auto download, no duplicate bytes and offline EVC execution', () async {
    final bytes = compileModule({
      'patch': {
        'main.dart': "import 'package:flutter/widgets.dart'; Widget main()=> Text('hello');",
      },
    });
    await publish('2.0.0', bytes: bytes);
    final ready = kit.events.firstWhere((e) => e.phase == Phase.ready);
    kit.schedule(autoDownload: true);
    await ready.timeout(const Duration(seconds: 10));
    kit.stop();
    await stage(kit);
    expect(hits.where((n) => n.endsWith('.evc')), hasLength(1));
    server.clear();
    final module = await kit.bootDart<Widget>();
    expect((module!.value as Text).data, 'hello');
    await kit.confirm();
    expect((await host().bootDart<Widget>())!.trial, isFalse);
  });

  test('reject path traversal, non HTTPS and unusable metadata', () {
    expect(() => Artifact('../app.exe', 5, 'a' * 64), throwsFormatException);
    expect(
      () => UpdateKit(
        app: 'test',
        channel: 'stable',
        target: 'linux-x64',
        current: '1.0.0',
        abi: 'A',
        feed: Uri.parse('http://example.com/update.json'),
        storage: dir,
        publicKey: public,
      ),
      throwsFormatException,
    );
  });

  for (final mode in ['valid', 'ignored', 'corrupt']) {
    test('rebuild signed installer with HTTP range response = $mode', () async {
      const size = Artifact.blockSize;
      final bytes = List.filled(size + 3, 7);
      final seed = await File('${dir.path}/old.AppImage')
          .writeAsBytes([...bytes.take(size), 0, 0, 0]);
      final latest = await File('${dir.path}/app.AppImage').writeAsBytes(bytes);
      final asset = await Artifact.fromFile(latest, differential: true);
      final envelope = await Release(
        app: 'demo',
        channel: 'stable',
        target: 'linux-x64',
        version: '2.0.0',
        installer: asset,
      ).sign(key);
      final requests = <String?>[];
      final client = MockClient((request) async {
        if (request.url.path.endsWith('.json')) {
          return http.Response(envelope, 200);
        }
        final range = request.headers['range'];
        requests.add(range);
        if (mode != 'ignored' && range != null) {
          return http.Response.bytes(
            mode == 'corrupt' ? [0, 1, 2] : bytes.sublist(size),
            206,
            headers: {
              'content-range': 'bytes $size-${size + 2}/${bytes.length}',
            },
          );
        }
        return http.Response.bytes(bytes, 200);
      });
      final updater = host(target: 'linux-x64', client: client);
      await updater.download((await updater.check())!, reuseFrom: seed);
      expect(requests, ['bytes=$size-${size + 2}', if (mode != 'valid') null]);
      expect((await updater.pendingInstaller())!.version, '2.0.0');
      expect((await seed.readAsBytes()).last, 0);
    });
  }

  test(
    'retry transient errors, coalesce checks, and flush only on consent',
    () async {
      await publish('1.2.0', target: 'windows-x64', installer: 'app.exe');
      var checks = 0;
      final events = <UpdateEvent>[];
      final updater = host(
        target: 'windows-x64',
        abi: 'B',
        client: MockClient((request) async {
          final name = request.url.pathSegments.last;
          if (name == 'update.json' && checks++ == 0) {
            return http.Response('', 503);
          }
          return http.Response.bytes(server[name]!, 200);
        }),
      );
      updater.events.listen(events.add);
      var flushes = 0;
      final lifecycle = AutoUpdater(
        updater,
        autoInstallOnAppQuit: true,
        prepareToQuit: () async {
          flushes++;
          return false;
        },
        quit: () async => fail('Vetoed quit'),
      );
      final first = lifecycle.checkForUpdates();
      expect(lifecycle.checkForUpdates(), same(first));
      expect((await first)!.kind, UpdateKind.installer);
      expect(checks, 2);
      expect((await updater.pendingInstaller())!.version, '1.2.0');
      expect(await lifecycle.onExitRequested(), isFalse);
      expect(await lifecycle.quitAndInstall(), isFalse);
      expect(flushes, 2);
      expect(events.map((e) => e.phase), contains(Phase.retrying));
    },
  );

  test('restart from zero after a truncated resume record', () async {
    await publish('2.0.0');
    final requests = <Map<String, String>>[];
    final next = host(
      retries: 0,
      client: MockClient((r) async {
        if (r.url.path.endsWith('.json')) {
          return http.Response.bytes(server['update.json']!, 200);
        }
        requests.add(r.headers);
        final data = server['main.evc']!;
        return http.Response.bytes(
          requests.length == 1 ? data.take(2).toList() : data,
          200,
          headers: {'etag': '"ok"'},
        );
      }),
    );
    final offer = (await next.check())!;
    await expectLater(
      next.download(offer),
      throwsA(isA<http.ClientException>()),
    );
    final marker = dir
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((f) => f.path.endsWith('.validator'));
    await marker.writeAsBytes([0xff, 0xfe]);
    await next.check();
    expect(next.lastEvent!.received, 0);
    await next.download(offer);
    expect(requests.length, 2);
    expect(requests.last.containsKey('range'), isFalse);
    expect(await marker.exists(), isFalse);
    expect(await boot(next), '2.0.0');
  });

  for (final validFull in [true, false]) {
    test(
      'corrupted prefix with unchanged ETag retries one full file, valid = $validFull',
      () async {
        await publish('2.0.0');
        final data = server['main.evc']!;
        final ranges = <String?>[];
        final desktop = host(
          retries: 0,
          client: MockClient((r) async {
            if (r.url.path.endsWith('.json')) {
              return http.Response.bytes(server['update.json']!, 200);
            }
            ranges.add(r.headers['range']);
            switch (ranges.length) {
              case 1:
                return http.Response.bytes(
                  data.take(2).toList(),
                  200,
                  headers: {'etag': '"same"'},
                );
              case 2:
                return http.Response.bytes(
                  data.sublist(2),
                  206,
                  headers: {'etag': '"same"', 'content-range': 'bytes 2-4/5'},
                );
              case 3:
                return http.Response.bytes(
                  validFull ? data : List.filled(data.length, 0),
                  200,
                );
              default:
                fail('Unbounded fallback');
            }
          }),
        );
        final offer = (await desktop.check())!;
        await expectLater(
          desktop.download(offer),
          throwsA(isA<http.ClientException>()),
        );
        final part = await dir
            .list(recursive: true)
            .firstWhere((e) => e.path.endsWith('.part'));
        await (part as File).writeAsBytes([0, 0]);
        if (validFull) {
          await desktop.download(offer);
          expect(await boot(desktop), '2.0.0');
        } else {
          await expectLater(desktop.download(offer), throwsFormatException);
          expect(await boot(desktop), isNull);
        }
        expect(ranges, [null, 'bytes=2-4', null]);
        expect(await part.exists(), isFalse);
      },
    );
  }

  test(
    'clearing a resumable transfer preserves confirmed and staged releases',
    () async {
      await publish('1.1.0');
      await stage(kit);
      await boot(kit);
      await kit.confirm();
      await publish('1.2.0');
      await stage(kit);
      await publish('1.3.0');
      final client = host(
        retries: 0,
        client: MockClient((request) async {
          if (request.url.path.endsWith('.json')) {
            return http.Response.bytes(server['update.json']!, 200);
          }
          return http.Response.bytes([1, 2], 200, headers: {'etag': '"a"'});
        }),
      );
      await expectLater(stage(client), throwsA(isA<http.ClientException>()));
      final partial = await dir
          .list(recursive: true)
          .firstWhere((e) => e.path.endsWith('.part'));
      final folder = partial.parent;
      final unrelated = await File('${folder.path}/other.part')
          .writeAsString('keep');
      final abandoned = await File('${folder.path}/aot-${'d' * 64}.aot')
          .writeAsBytes([1]);
      final neighbor = await File('${folder.path}/${'f' * 64}.other')
          .writeAsString('keep');
      final orphan = await File('${folder.path}/${'e' * 64}.evc')
          .writeAsString('expired');
      await kit.skip('1.4.0');
      expect(await neighbor.readAsString(), 'keep');
      expect(await orphan.exists(), isFalse);
      final usage = await kit.downloadCacheUsage();
      expect(usage, (
        temporaryFiles: 3,
        temporaryBytes: 6,
        chunkFiles: 0,
        chunkBytes: 0,
      ));
      final controller = AutoUpdater(
        kit,
        autoDownload: false,
        prepareToQuit: () async => false,
        quit: () async {},
      );
      await controller.checkForUpdates();
      expect(controller.resumableBytes, 2);
      expect(await kit.clearDownloadCache(), usage);
      expect(controller.resumableBytes, 0);
      expect(controller.canResumeDownload, isFalse);
      expect(await unrelated.readAsString(), 'keep');
      expect(await partial.exists(), isFalse);
      expect(await abandoned.exists(), isFalse);
      expect((await kit.clearDownloadCache()).temporaryFiles, 0);
      final status = await kit.recoveryStatus();
      expect(status.pending!.version, '1.2.0');
      expect(status.active!.version, '1.1.0');
      expect(await boot(kit), '1.2.0');
      await kit.reject();
      expect(await boot(kit), '1.1.0');
    },
  );

  test(
    'cache age keeps resume pairs together and preserves progress',
    () async {
      await publish('1.3.0');
      final client = host(
        retries: 0,
        client: MockClient((request) async {
          if (request.url.path.endsWith('.json')) {
            return http.Response.bytes(server['update.json']!, 200);
          }
          return http.Response.bytes([1, 2], 200, headers: {'etag': '"a"'});
        }),
      );
      await expectLater(stage(client), throwsA(isA<http.ClientException>()));
      await kit.check();
      expect(kit.lastEvent?.received, 2);
      final folder = dir.listSync().whereType<Directory>().single;
      final files = folder.listSync().whereType<File>();
      final part = files.singleWhere((file) => file.path.endsWith('.part'));
      final tag = files.singleWhere((file) => file.path.endsWith('.validator'));
      final old = DateTime.utc(2020);
      final cutoff = DateTime.utc(2021);
      await tag.setLastModified(old);
      await part.setLastModified(cutoff);
      final stale = await File('${folder.path}/aot-${'a' * 64}.part')
          .writeAsBytes([4]);
      await stale.setLastModified(old);
      final preview = await kit.downloadCacheUsage(modifiedBefore: cutoff);
      expect(preview.temporaryFiles, 1);
      expect(preview.temporaryBytes, 1);
      expect(await kit.clearDownloadCache(modifiedBefore: cutoff), preview);
      expect(await stale.exists(), isFalse);
      expect(kit.lastEvent?.received, 2);
      expect(await tag.exists(), isTrue);
      await part.setLastModified(old);
      await tag.setLastModified(cutoff);
      expect(
        (await kit.clearDownloadCache(modifiedBefore: cutoff)).temporaryFiles,
        0,
      );
      expect(await part.exists(), isTrue);
      expect(kit.lastEvent?.received, 2);
      await tag.setLastModified(old);
      final removed = await kit.clearDownloadCache(modifiedBefore: cutoff);
      expect(removed.temporaryFiles, 2);
      expect(removed.temporaryBytes, 5);
      expect(kit.lastEvent?.received, 0);
      expect(await part.exists(), isFalse);
      expect(await tag.exists(), isFalse);
    },
  );

  test('chunk age filtering requires explicit shared cleanup', () async {
    final cacheName = sha256.convert(
      utf8.encode(jsonEncode([kit.app, kit.target])),
    );
    final cache = await Directory('${dir.path}/chunks-$cacheName').create();
    final old = await File('${cache.path}/${'a' * 64}').writeAsBytes([1, 2]);
    final recent = await File('${cache.path}/${'b' * 64}').writeAsBytes([3]);
    final cutoff = DateTime.utc(2021);
    await old.setLastModified(DateTime.utc(2020));
    expect(
      (await kit.clearDownloadCache(modifiedBefore: cutoff)).chunkFiles,
      0,
    );
    final preview = await kit.downloadCacheUsage(
      modifiedBefore: cutoff,
      includeSharedChunks: true,
    );
    expect(preview.chunkFiles, 1);
    expect(preview.chunkBytes, 2);
    expect(
      await kit.clearDownloadCache(
        modifiedBefore: cutoff,
        includeSharedChunks: true,
      ),
      preview,
    );
    expect(await old.exists(), isFalse);
    expect(await recent.exists(), isTrue);
  });

  test(
    'cache cleanup skips linked files and refuses a linked chunk directory',
    () async {
      await kit.skip('1.1.0');
      final root = dir.listSync().whereType<Directory>().single;
      final other = await dir.createTemp('external');
      final actual = await File('${other.path}/${'d' * 64}')
          .writeAsString('keep');
      final link = await Link('${root.path}/${'e' * 64}.part')
          .create(actual.path);
      final cacheName = sha256.convert(
        utf8.encode(jsonEncode([kit.app, kit.target])),
      );
      await Link('${dir.path}/chunks-$cacheName').create(other.path);
      expect((await kit.clearDownloadCache()).temporaryFiles, 0);
      await expectLater(
        kit.clearDownloadCache(includeSharedChunks: true),
        throwsA(isA<FileSystemException>()),
      );
      expect(await link.exists(), isTrue);
      expect(await actual.readAsString(), 'keep');
    },
    skip: Platform.isWindows,
  );

  test('a linked storage namespace cannot redirect app writes', () async {
    await kit.skip('1.1.0');
    final from = dir.listSync().whereType<Directory>().single;
    final retained = await from.rename('${dir.path}/retained');
    final external = await dir.createTemp('unrelated');
    final link = await Link(from.path).create(external.path);
    await expectLater(kit.skip('1.2.0'), throwsA(isA<FileSystemException>()));
    expect(await external.list().toList(), isEmpty);
    await link.delete();
    await retained.rename(from.path);
    await kit.skip('1.3.0');
  }, skip: Platform.isWindows);

  for (final changed in [true, false]) {
    test(
      'resumable download across restart, validator changed = $changed',
      () async {
        await publish('2.0.0');
        final headers = <Map<String, String>>[];
        final bytes = server['main.evc']!;
        final client = MockClient((request) async {
          if (request.url.path.endsWith('.json')) {
            return http.Response.bytes(server['update.json']!, 200);
          }
          headers.add(request.headers);
          if (headers.length == 1) {
            return http.Response.bytes(
              bytes.take(2).toList(),
              200,
              headers: {'etag': '"one"'},
            );
          }
          if (headers.length == 2) {
            return http.Response.bytes(
              bytes.sublist(2),
              206,
              headers: {
                'etag': changed ? '"two"' : '"one"',
                'content-range': 'bytes 2-4/5',
              },
            );
          }
          return http.Response.bytes(bytes, 200);
        });
        await expectLater(
          stage(host(client: client, retries: 0)),
          throwsA(isA<http.ClientException>()),
        );
        final next = host(client: client);
        final progress = <UpdateEvent>[];
        next.events.listen(progress.add);
        await stage(next);
        expect(await boot(next), '2.0.0');
        expect(headers[1]['Range'], 'bytes=2-4');
        expect(headers[1]['If-Range'], '"one"');
        expect(headers.length, changed ? 3 : 2);
        final last = progress.lastWhere((e) => e.phase == Phase.downloading);
        expect(last.received, 5);
        expect(last.transferred, changed ? 5 : 3);
        expect(
          progress.lastWhere((e) => e.phase == Phase.ready).transferred,
          last.transferred,
        );
        expect(last.bytesPerSecond, greaterThan(0));
        expect(
          dir
              .listSync(recursive: true)
              .where(
                (e) =>
                    e.path.endsWith('.validator') || e.path.endsWith('.part'),
              ),
          isEmpty,
        );
      },
    );
  }

  for (final desktop in [true, false]) {
    test(
      'server cooldown postpones a periodic check (desktop=$desktop)',
      () async {
        const interval = Duration(seconds: 10);
        var calls = 0;
        final limited = host(
          retries: 0,
          client: MockClient((r) async {
            calls++;
            return http.Response('', 429, headers: {'retry-after': '300'});
          }),
        );
        await expectLater(limited.check(), throwsA(isA<UpdateHttpException>()));
        final before = limited.lastEvent;
        final timers = <Duration>[];
        await runZoned(
          () async {
            if (desktop) {
              final session = await FlutterUpdateKit.initialize(
                kit: limited,
                checkInterval: interval,
                prepareToQuit: () async => false,
                quit: () async {},
                onError: (_) => fail('Unexpected duplicate failure'),
              );
              session.pauseChecks();
              session.resumeChecks();
              await session.close();
            } else {
              limited.schedule(every: interval);
              limited.stop();
              limited.schedule(every: interval, immediately: false);
              limited.stop();
            }
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (self, parent, zone, duration, callback) {
              if (duration >= interval) timers.add(duration);
              return parent.createTimer(zone, duration, callback);
            },
          ),
        );
        expect(calls, 1);
        expect(limited.lastEvent, before);
        expect(timers.map((d) => d.inSeconds), [
          inInclusiveRange(295, 300),
          inInclusiveRange(295, 300),
        ]);
        expect(
          limited.nextCheckDelay(const Duration(hours: 1)),
          const Duration(hours: 1),
        );
        expect(
          () => limited.nextCheckDelay(const Duration(seconds: -1)),
          throwsArgumentError,
        );
      },
    );
  }

  test(
    'a healthy mirror keeps polling open until every origin is limited',
    () async {
      await publish('2.1.0');
      var backupChecks = 0;
      final limited = host(
        retries: 0,
        mirrors: [Uri.https('backup.example', '/feed/')],
        client: MockClient((r) async {
          if (r.url.host == 'backup.example') {
            if (++backupChecks == 1) {
              return http.Response.bytes(server['update.json']!, 200);
            }
            return http.Response('', 429, headers: {'retry-after': '120'});
          }
          return http.Response('', 503, headers: {'retry-after': '600'});
        }),
      );
      expect(await limited.check(), isNotNull);
      expect(limited.feedRetryAt, isNotNull);
      expect(limited.nextCheckDelay(), Duration.zero);
      await expectLater(limited.check(), throwsA(isA<UpdateHttpException>()));
      expect(limited.nextCheckDelay().inSeconds, inInclusiveRange(115, 120));
      expect(
        limited.feedRetryAt!.difference(DateTime.now()).inSeconds,
        inInclusiveRange(595, 600),
      );
      expect(backupChecks, 2);
    },
  );

  test(
    'respect Retry-After on the feed and allow subsequent downloads',
    () async {
      await publish('2.1.0');
      final watch = Stopwatch();
      var calls = 0;
      final limited = host(
        client: MockClient((r) async {
          if (++calls == 1) {
            watch.start();
            return http.Response('', 429, headers: {'Retry-After': '1'});
          }
          expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(990));
          return http.Response.bytes(server[r.url.pathSegments.last]!, 200);
        }),
      );
      await stage(limited);
      expect(calls, 3);
    },
  );

  test(
    'diagnostics distinguish an HTTP response from a local cooldown',
    () async {
      final limited = host(
        client: MockClient(
          (r) async => http.Response(
            'private response',
            503,
            headers: {'retry-after': '600', 'x-private': 'private header'},
          ),
        ),
      );
      final diagnostics = UpdateDiagnostics(limited);
      addTearDown(diagnostics.close);
      for (final cached in [false, true]) {
        await expectLater(
          limited.check(),
          throwsA(
            isA<UpdateHttpException>()
                .having((e) => e.statusCode, 'status', 503)
                .having((e) => e.fromCooldown, 'cached', cached),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        final failure = diagnostics.snapshot().last;
        expect(failure['phase'], 'failed');
        expect(failure['statusCode'], 503);
        expect(failure['fromCooldown'], cached);
        expect(failure['retryAt'], limited.feedRetryAt!.toIso8601String());
      }
      expect(diagnostics.exportJson(), isNot(contains('private')));
      expect(diagnostics.exportJson(), isNot(contains('github')));
      expect(diagnostics.exportJson(), isNot(contains('update.json')));
    },
  );

  test('a missing object reports a status without a retry deadline', () async {
    await expectLater(
      kit.check(),
      throwsA(
        isA<UpdateHttpException>()
            .having((e) => e.statusCode, 'status', 404)
            .having((e) => e.fromCooldown, 'cached', isFalse)
            .having((e) => e.retryAt, 'deadline', isNull),
      ),
    );
  });

  test(
    'absolute Retry-After uses the origin clock for desktop checks',
    () async {
      final limited = host(
        client: MockClient(
          (_) async => http.Response(
            '',
            503,
            headers: {
              'Date': 'Wed, 21 Oct 2015 07:28:00 GMT',
              'Retry-After': 'Wed, 21 Oct 2015 07:33:00 GMT',
            },
          ),
        ),
      );
      await expectLater(limited.check(), throwsA(isA<UpdateHttpException>()));
      expect(limited.nextCheckDelay().inSeconds, inInclusiveRange(295, 300));
    },
  );

  test(
    'long Retry-After fails fast and suppresses checks for that origin',
    () async {
      for (final value in [
        HttpDate.format(DateTime.now().toUtc().add(const Duration(minutes: 5))),
        '999999999999999999999999999999999999',
      ]) {
        var calls = 0;
        final limited = host(
          client: MockClient((r) async {
            calls++;
            return http.Response('', 503, headers: {'retry-after': value});
          }),
        );
        for (var i = 0; i < 2; i++) {
          await expectLater(
            limited.check().timeout(const Duration(seconds: 2)),
            throwsA(isA<HttpException>()),
          );
        }
        expect(calls, 1);
      }
    },
  );

  test('cancel an advertised delay without sending another request', () async {
    int calls = 0;
    final limited = host(
      client: MockClient((r) async {
        calls++;
        return http.Response('', 429, headers: {'retry-after': '25'});
      }),
    );
    limited.events.listen((e) {
      if (e.phase == Phase.retrying) limited.cancel();
    });
    await expectLater(
      limited.check().timeout(const Duration(seconds: 2)),
      throwsA(isA<http.RequestAbortedException>()),
    );
    expect(calls, 1);
  });

  test('no retries for rejected bytes and cancelled retry timers', () async {
    await publish('2.1.0');
    server['main.evc'] = [0, 1, 2, 3, 4];
    await expectLater(stage(kit), throwsFormatException);
    expect(hits.where((name) => name.endsWith('.evc')), hasLength(1));
    int calls = 0;
    final interrupted = host(
      client: MockClient((request) async {
        calls++;
        return http.Response('', 503);
      }),
    );
    interrupted.events.listen((event) {
      if (event.phase == Phase.retrying) interrupted.cancel();
    });
    await expectLater(
      interrupted.check(),
      throwsA(isA<http.RequestAbortedException>()),
    );
    expect(calls, 1);
  });

  test('named methods share one verified service and reject unprobed calls', () async {
    const source =
        'int price(int amount) => 120 ~/ amount; bool allowed(int count) => count < 5;';
    await publish(
      '1.1.0',
      bytes: compileLogic({
        'patch': {'main.dart': source},
      }),
    );
    await stage(kit);
    final service = (await kit.bootServices({
      'price': ServiceProbe<int>({'amount': 4}, (n) => n == 30),
      'allowed': ServiceProbe<bool>({'count': 6}, (ok) => !ok),
    }))!;
    expect(service.trial, isTrue);
    final adapter = service.value;
    expect(
      await adapter.invokeFunction<int>('price', {'amount': 3}, () => -1),
      40,
    );
    expect(
      await adapter.invokeFunction<bool>('allowed', {'count': 4}, () => false),
      isTrue,
    );
    expect(await adapter.invokeFunction<int>('unknown', {}, () => -5), -5);
    expect(adapter.disabled, isFalse);
    await kit.confirm();
    expect(
      await adapter.invokeFunction<int>('price', {'amount': 0}, () => -1),
      -1,
    );
    expect(adapter.disabled, isTrue);
    expect(
      await adapter.invokeFunction<bool>('allowed', {'count': 4}, () => false),
      isFalse,
    );
    await publish(
      '1.2.0',
      bytes: compileLogic({
        'patch': {'main.dart': source.replaceFirst('count < 5', 'count < 20')},
      }),
    );
    await stage(kit);
    final recovered = await kit.bootServices({
      'price': ServiceProbe<int>({'amount': 4}, (n) => n == 30),
      'allowed': ServiceProbe<bool>({'count': 6}, (ok) => !ok),
    });
    expect(recovered?.version, '1.1.0');
    expect(recovered?.trial, isFalse);
  });

  test('typed service probes once, calls with fresh data and falls back on a runtime fault', () async {
    const source = 'int main(int value) => 12 ~/ value;';
    expect(
      generateBinding(source, 'PriceService'),
      contains("invoke<int>({'value': v0}"),
    );
    expect(
      () => generateBinding('dynamic main(dynamic x) => x;', 'Bad'),
      throwsFormatException,
    );
    await publish(
      '1.1.0',
      bytes: compileLogic({
        'patch': {'main.dart': source},
      }),
    );
    await stage(kit);
    final probe = await kit.bootService<int>(
      sample: {'value': 3},
      accepts: (n) => n == 4,
    );
    final logic = probe!.value;
    expect(await logic.invoke<int>({'value': 4}, () => -1), 3);
    await kit.confirm();
    expect(await logic.invoke<int>({'value': 0}, () => -1), -1);
    expect(logic.disabled, isTrue);
    expect(await logic.invoke<int>({'value': 3}, () => -2), -2);
  });

  test(
    'embedded sequence floor protects first use, pending and confirmed modules',
    () async {
      expect(() => host(minimumSequence: -1), throwsFormatException);
      await publish('1.1.0');
      final guarded = host(minimumSequence: 5);
      await expectLater(guarded.check(manual: true), throwsFormatException);
      await stage(kit);
      expect(await boot(kit), '1.1.0');
      await kit.confirm();
      await publish('1.2.0');
      final signed = await Release.verify(
        utf8.decode(server['update.json']!),
        await key.extractPublicKey(),
      );
      Future<void> issue(int n) async {
        final release = signed.promote(
          toChannel: 'stable',
          toVersion: '1.2.0',
          nextSequence: n,
        );
        server['update.json'] = utf8.encode(await release.sign(key));
      }

      await issue(4);
      await expectLater(guarded.check(), throwsFormatException);
      final stale = (await kit.check())!;
      await expectLater(guarded.download(stale), throwsFormatException);
      await kit.download(stale);
      expect(await boot(guarded), '1.1.0');
      expect((await guarded.recoveryStatus()).pending?.version, '1.2.0');
      await issue(5);
      await stage(guarded);
      expect(await boot(guarded), '1.2.0');
      await guarded.confirm();
      await issue(4);
      await expectLater(guarded.check(), throwsFormatException);
    },
  );

  test('embedded sequence floor blocks offline installer handoff', () async {
    await publish('1.1.0', target: 'windows-x64', installer: 'tool.exe');
    final legacy = host(target: 'windows-x64', abi: 'installer');
    await stage(legacy);
    final guarded = host(
      target: 'windows-x64',
      abi: 'installer',
      minimumSequence: 1,
    );
    expect(await guarded.pendingInstaller(), isNull);
    await expectLater(guarded.launchInstaller(), throwsStateError);
    expect((await legacy.pendingInstaller())?.version, '1.1.0');
  });

  test(
    'signed release controls persist offline and disallow policy replay',
    () async {
      await publish('1.1.0');
      final older = utf8.decode(server['update.json']!);
      final first = await Release.verify(older, await key.extractPublicKey());
      final promoted = first.promote(
        toChannel: 'beta',
        toVersion: '1.1.0',
        nextSequence: 1,
      );
      expect(promoted.module?.digest, first.module?.digest);
      await kit.skip('1.1.0');
      Future<void> issue(
        int seq, {
        int rollout = 100,
        Set<String> revoked = const {},
      }) async {
        final release = Release(
          app: 'demo',
          target: 'macos-arm64',
          channel: 'stable',
          abi: 'A',
          version: '1.1.0',
          module: first.module,
          sequence: seq,
          rollout: rollout,
          revoked: revoked,
          mandatoryAfter: rollout == 100 ? DateTime.utc(2020) : null,
        );
        server['update.json'] = utf8.encode(await release.sign(key));
      }

      await issue(1);
      final stale = (await kit.check())!;
      await issue(2, rollout: 0);
      expect(await kit.check(), isNull);
      await expectLater(kit.download(stale), throwsFormatException);
      await issue(3);
      await stage(kit);
      expect(await boot(kit), '1.1.0');
      await kit.confirm();
      await issue(4, revoked: {'1.1.0'});
      expect(await kit.check(), isNull);
      expect(await boot(host()), isNull);
      server['update.json'] = utf8.encode(older);
      await expectLater(host().check(), throwsFormatException);
      await issue(5);
      await expectLater(kit.check(), throwsFormatException);
    },
  );

  test(
    'invalid journal never executes, collects or replaces a confirmed module',
    () async {
      await publish('1.1.0');
      await stage(kit);
      expect(await boot(kit), '1.1.0');
      await kit.confirm();
      final file = dir
          .listSync(recursive: true)
          .whereType<File>()
          .singleWhere((f) => f.path.endsWith('state.json'));
      final valid = await file.readAsString();
      final state = jsonDecode(valid) as Map<String, dynamic>;
      final active = state['active'];
      var decoded = false;
      for (final broken in [
        '{',
        'null',
        '[]',
        ' ' * (512 * 1024 + 1),
        jsonEncode({...state, 'active': false}),
        jsonEncode({...state, 'aliased': active}),
        jsonEncode({...state, 'floor': '0.9.0'}),
        jsonEncode({...state, 'previous': active}),
        jsonEncode({...state, 'pending': active}),
        jsonEncode({
          ...state,
          'pending': active,
          'installer': active,
          'staged': '1.2.0',
        }),
        jsonEncode({...state}..remove('floor')),
      ]) {
        await file.writeAsString(broken);
        await expectLater(
          host().boot((_) => decoded = true),
          throwsFormatException,
        );
        await expectLater(host().skip('1.3.0'), throwsFormatException);
        expect(decoded, isFalse);
        expect(await file.readAsString(), broken);
      }
      await file.writeAsString(valid);
      await File('${file.parent.path}/state.tmp').writeAsString('interrupted');
      await host().skip('1.2.0');
      expect(await boot(host()), '1.1.0');
    },
  );

  test('does not follow a replacement link in a journal write', () async {
    await kit.skip('1.1.0');
    final file = dir
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((f) => f.path.endsWith('state.json'));
    final valid = await file.readAsString();
    final unrelated = await File('${dir.path}/keep').writeAsString('preserve');
    final link = await Link('${file.parent.path}/state.tmp')
        .create(unrelated.path);
    await expectLater(kit.skip('1.2.0'), throwsA(isA<FileSystemException>()));
    expect(await unrelated.readAsString(), 'preserve');
    expect(await file.readAsString(), valid);
    await link.delete();
    await kit.skip('1.3.0');
  }, skip: Platform.isWindows);

  test(
    'cancelling verification leaves the large module available for trial',
    () async {
      final content = List.filled(1024 * 1024 + 9, 65);
      await publish('1.1.0', bytes: content);
      await stage(kit);
      final pending = kit.boot((_) => fail('cancelled before activation'));
      kit.cancel();
      await expectLater(pending, throwsA(isA<http.RequestAbortedException>()));
      expect((await kit.recoveryStatus()).pending?.version, '1.1.0');
      final trial = await kit.boot((bytes) => bytes.length);
      expect(trial?.trial, isTrue);
      expect(trial?.value, content.length);
      await kit.confirm();
      final file = dir
          .listSync(recursive: true)
          .whereType<File>()
          .singleWhere(
            (entry) =>
                entry.path.endsWith('.evc') && entry.parent.path != dir.path,
          );
      content.last = 66;
      await file.writeAsBytes(content);
      expect(await kit.boot((_) => fail('damaged module')), isNull);
      expect((await kit.recoveryStatus()).active, isNull);
    },
  );

  test(
    'temporary storage failure preserves both a pending and an active module',
    () async {
      await publish('1.1.0');
      await stage(kit);
      final journal = dir
          .listSync(recursive: true)
          .whereType<File>()
          .singleWhere((f) => f.path.endsWith('state.json'));
      for (final trial in [true, false]) {
        final original = await journal.readAsString();
        final requests = hits.length;
        await expectLater(
          _failReads('.evc', () => boot(kit)),
          throwsA(isA<FileSystemException>()),
        );
        expect(await journal.readAsString(), original);
        final loaded = (await kit.boot(utf8.decode))!;
        expect(loaded.trial, trial);
        expect(loaded.value, '1.1.0');
        if (trial) await kit.confirm();
        expect(hits.length, requests);
      }
    },
  );

  test(
    'I/O inside the decoder still consumes the trial and rolls back',
    () async {
      await publish('1.1.0');
      await stage(kit);
      expect(await boot(kit), '1.1.0');
      await kit.confirm();
      await publish('1.2.0');
      await stage(kit);
      final result = await kit.boot((bytes) {
        final text = utf8.decode(bytes);
        if (text == '1.2.0') throw const FileSystemException('Decoder failed');
        return text;
      });
      expect(result!.value, '1.1.0');
      expect(result.trial, isFalse);
      expect(await kit.check(), isNull);
    },
  );

  test('a signed policy survives truncation, a split write and deletion of either copy', () async {
    await publish('1.1.0');
    final module = (await Release.verify(
      utf8.decode(server['update.json']!),
      await key.extractPublicKey(),
    )).module;
    Future<String> policy(
      int sequence, {
      bool revoke = false,
      int rollout = 100,
    }) => Release(
      app: 'demo',
      channel: 'stable',
      abi: 'A',
      version: '1.1.0',
      target: 'macos-arm64',
      module: module,
      sequence: sequence,
      rollout: rollout,
      revoked: revoke ? {'1.1.0'} : {},
    ).sign(key);
    final original = await policy(1);
    server['update.json'] = utf8.encode(original);
    await stage(kit);
    final primary = dir
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((f) => f.path.endsWith('policy.json'));
    final mirror = File('${primary.parent.path}/policy.mirror');
    await primary.writeAsString('{');
    expect(await boot(kit), '1.1.0');
    expect(await primary.readAsString(), original);
    await mirror.delete();
    await kit.confirm();
    expect(await mirror.readAsString(), original);
    await primary.delete();
    expect(await boot(host()), '1.1.0');
    expect(await primary.readAsString(), original);
    await mirror.writeAsString(await policy(1, rollout: 0));
    await expectLater(host().check(), throwsFormatException);
    final withdrawn = await policy(2, revoke: true);
    await mirror.writeAsString(withdrawn);
    final offline = host();
    await expectLater(
      _failReads('policy.mirror', () => boot(offline)),
      throwsA(isA<FileSystemException>()),
    );
    expect(await mirror.readAsString(), withdrawn);
    expect(await primary.readAsString(), original);
    expect((await offline.recoveryStatus()).active?.version, '1.1.0');
    expect(await boot(host()), isNull);
    expect(await primary.readAsString(), withdrawn);
    await expectLater(host().check(), throwsFormatException);
    await primary.writeAsString('{}');
    await mirror.writeAsString('invalid');
    await expectLater(host().check(), throwsFormatException);
  });

  test('missing local policy cannot authorize a sequenced trial', () async {
    await publish('1.1.0');
    final release = await Release.verify(
      utf8.decode(server['update.json']!),
      await key.extractPublicKey(),
    );
    server['update.json'] = utf8.encode(
      await release
          .promote(toChannel: 'stable', toVersion: '1.1.0', nextSequence: 2)
          .sign(key),
    );
    await stage(kit);
    expect(await boot(kit), '1.1.0');
    for (final file in dir.listSync(recursive: true).whereType<File>()) {
      if (file.path.endsWith('policy.json') ||
          file.path.endsWith('policy.mirror')) {
        await file.delete();
      }
    }
    await expectLater(kit.confirm(), throwsFormatException);
    await kit.reject();
  });

  for (final mirrorTag in ['"secondary"', null]) {
    test(
      'mirror after header-only failure owns the validator ($mirrorTag)',
      () async {
        await publish('1.1.0');
        final ranges = <String?>[];
        final validators = <String?>[];
        final client = host(
          retries: 0,
          mirrors: [Uri.https('backup.example', '/assets/')],
          client: MockClient.streaming((request, _) async {
            final name = request.url.pathSegments.last;
            final bytes = server[name]!;
            if (name == 'update.json') {
              return http.StreamedResponse(Stream.value(bytes), 200);
            }
            ranges.add(request.headers['range']);
            validators.add(request.headers['if-range']);
            if (ranges.length == 1) {
              return http.StreamedResponse(
                (() async* {
                  yield <int>[];
                  throw http.ClientException('disconnected');
                })(),
                200,
                headers: {'etag': '"primary"'},
              );
            }
            if (ranges.length == 2) {
              expect(request.url.host, 'backup.example');
              return http.StreamedResponse(
                Stream.value(bytes.sublist(0, 2)),
                200,
                headers: {'etag': ?mirrorTag},
              );
            }
            if (mirrorTag == null) {
              return http.StreamedResponse(Stream.value(bytes), 200);
            }
            return http.StreamedResponse(
              Stream.value(bytes.sublist(2)),
              206,
              headers: {'etag': mirrorTag, 'content-range': 'bytes 2-4/5'},
            );
          }),
        );
        final offer = (await client.check())!;
        await expectLater(
          client.download(offer),
          throwsA(isA<http.ClientException>()),
        );
        await client.download(offer);
        expect(ranges, [null, null, mirrorTag == null ? null : 'bytes=2-4']);
        expect(validators, [null, null, mirrorTag]);
        expect(await boot(client), '1.1.0');
      },
    );
  }

  test('trusted public mirrors and redacted local diagnostics', () async {
    await publish('1.1.0');
    final calls = <String>[];
    final updater = UpdateKit(
      app: 'demo',
      target: 'macos-arm64',
      channel: 'stable',
      abi: 'A',
      current: '1.0.0',
      storage: dir,
      publicKey: public,
      feed: Uri.https('primary.example', '/updates/update.json'),
      mirrors: [Uri.https('backup.example', '/secondary/')],
      client: MockClient((r) async {
        calls.add(r.url.host);
        if (r.url.host == 'primary.example') {
          return http.Response('unavailable', 503);
        }
        expect(r.headers.containsKey('authorization'), isFalse);
        return http.Response.bytes(server[r.url.pathSegments.last]!, 200);
      }),
    );
    addTearDown(updater.dispose);
    final diagnostics = UpdateDiagnostics(updater);
    await stage(updater);
    await Future<void>.delayed(Duration.zero);
    expect(calls, [
      'primary.example',
      'backup.example',
      'primary.example',
      'backup.example',
    ]);
    expect(diagnostics.exportJson(), isNot(contains('example')));
    expect(diagnostics.snapshot().last['phase'], 'ready');
    await diagnostics.close();
  });

  test(
    'preflight refuses low space and untrusted installers before handing off',
    () async {
      expect(await availableBytes(dir), greaterThan(0));
      await publish('2.0.0', target: 'windows-x64', installer: 'app.exe');
      var space = 1002;
      var checks = 0;
      final updater = UpdateKit(
        app: 'demo',
        target: 'windows-x64',
        channel: 'stable',
        abi: 'different',
        current: '1.0.0',
        storage: dir,
        publicKey: public,
        feed: Uri.https('primary.example', '/updates/update.json'),
        freeBytes: (_) async => space,
        reserveBytes: 1000,
        installerTrust: (_) async {
          checks++;
          return checks > 1;
        },
        client: MockClient(
          (r) async =>
              http.Response.bytes(server[r.url.pathSegments.last]!, 200),
        ),
      );
      addTearDown(updater.dispose);
      final report = UpdateDiagnostics(updater);
      addTearDown(report.close);
      await expectLater(stage(updater), throwsA(isA<FileSystemException>()));
      await Future<void>.delayed(Duration.zero);
      expect(report.snapshot().last['spacePhase'], 'download');
      expect(report.exportJson(), isNot(contains('availableBytes')));
      expect(await updater.pendingInstaller(), isNull);
      space = 1003;
      await stage(updater);
      await expectLater(updater.launchInstaller(), throwsFormatException);
      space = 1002;
      await expectLater(
        updater.launchInstaller(),
        throwsA(
          isA<UpdateSpaceException>()
              .having((e) => e.phase, 'phase', UpdateSpacePhase.install)
              .having((e) => e.requiredBytes, 'required', 3)
              .having((e) => e.reserveBytes, 'reserve', 1000)
              .having((e) => e.availableBytes, 'available', 1002)
              .having((e) => e.path, 'path', isEmpty),
        ),
      );
      expect(checks, 2);
    },
  );

  test(
    'native handoff checks the installation volume separately from staging',
    () async {
      await publish('2.0.0', target: 'windows-x64', installer: 'app.exe');
      final target = await dir.createTemp('installation-');
      var trusted = false;
      var checked = 0;
      final policy = InstallerPreflight(
        destination: target,
        requiredBytes: 1024,
        reserveBytes: 256,
        trust: (file, version) async =>
            trusted && version == '2.0.0' && file.path.endsWith('.exe'),
        freeBytes: (volume) async {
          expect(volume.path, await target.resolveSymbolicLinks());
          checked++;
          return 1279;
        },
      );
      final updater = UpdateKit(
        app: 'demo',
        target: 'windows-x64',
        channel: 'stable',
        abi: 'installer',
        current: '1.0.0',
        storage: dir,
        publicKey: public,
        feed: Uri.https('example.org', '/update.json'),
        verifyPackage: policy.verify,
        freeBytes: (_) async => 1000000,
        client: MockClient(
          (r) async =>
              http.Response.bytes(server[r.url.pathSegments.last]!, 200),
        ),
      );
      addTearDown(updater.dispose);
      await stage(updater);
      await expectLater(updater.launchInstaller(), throwsFormatException);
      expect(checked, 0);
      trusted = true;
      await expectLater(
        updater.launchInstaller(),
        throwsA(
          isA<UpdateSpaceException>()
              .having((e) => e.phase, 'phase', UpdateSpacePhase.install)
              .having((e) => e.requiredBytes, 'expanded', 1024),
        ),
      );
      expect(checked, 1);
      expect((await updater.pendingInstaller())!.version, '2.0.0');
    },
  );

  test(
    'package version policy runs alone and cannot skip final byte verification',
    () async {
      await publish('2.3.4', target: 'linux-x64', installer: 'demo.deb');
      var calls = 0;
      final updater = UpdateKit(
        app: 'demo',
        target: 'linux-x64',
        channel: 'stable',
        abi: 'installer',
        current: '1.0.0',
        storage: dir,
        publicKey: public,
        feed: Uri.https('example.org', '/update.json'),
        verifyPackage: (path, version) async {
          expect(File(path).isAbsolute, isTrue);
          expect(path, endsWith('.deb'));
          expect(version, '2.3.4');
          if (++calls == 1) return false;
          await File(path).writeAsBytes([3, 2, 1]);
          return true;
        },
        client: MockClient(
          (r) async =>
              http.Response.bytes(server[r.url.pathSegments.last]!, 200),
        ),
      );
      addTearDown(updater.close);
      await stage(updater);
      expect(calls, 0);
      await expectLater(
        updater.launchInstaller(),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'reason',
            contains('package policy'),
          ),
        ),
      );
      expect((await updater.pendingInstaller())?.version, '2.3.4');
      await expectLater(updater.launchInstaller(), throwsFormatException);
      expect(calls, 2);
      await expectLater(updater.pendingInstaller(), throwsFormatException);
    },
  );

  test(
    'installer handoff rechecks bytes and cancellation after preflight',
    () async {
      await publish('2.0.0', target: 'windows-x64', installer: 'app.exe');
      var cancel = true;
      late UpdateKit updater;
      updater = UpdateKit(
        app: 'demo',
        target: 'windows-x64',
        channel: 'stable',
        abi: 'preflight',
        current: '1.0.0',
        storage: dir,
        publicKey: public,
        feed: Uri.https('example.org', '/update.json'),
        installerTrust: (file) async {
          if (cancel) {
            updater.cancel();
          } else {
            final data = await file.readAsBytes();
            data[0] ^= 1;
            await file.writeAsBytes(data);
          }
          return true;
        },
        client: MockClient(
          (r) async =>
              http.Response.bytes(server[r.url.pathSegments.last]!, 200),
        ),
      );
      addTearDown(updater.dispose);
      await stage(updater);
      await expectLater(
        updater.launchInstaller(),
        throwsA(isA<http.RequestAbortedException>()),
      );
      expect(updater.lastEvent!.phase, Phase.cancelled);
      cancel = false;
      await expectLater(updater.launchInstaller(), throwsFormatException);
      expect(updater.lastEvent!.phase, Phase.failed);
      await expectLater(updater.pendingInstaller(), throwsFormatException);
    },
  );

  test(
    'aggregate guard pauses unhealthy releases and rejects old signing keys',
    () async {
      await publish('1.2.0');
      final release = await Release.verify(
        utf8.decode(server['update.json']!),
        await key.extractPublicKey(),
      );
      Release gate(int n, int failures) => release.withHealth(
        RolloutHealth(
          version: '1.2.0',
          samples: n,
          failures: failures,
          minimumSamples: 50,
          maxFailureBasisPoints: 100,
        ),
        nextSequence: 2,
        requestedRollout: 80,
      );
      expect(gate(10, 0).rollout, 0);
      expect(gate(100, 2).rollout, 0);
      expect(gate(100, 1).rollout, 80);
      final newKey = await Ed25519().newKeyPair();
      final updater = UpdateKit(
        app: 'demo',
        target: 'macos-arm64',
        channel: 'stable',
        abi: 'A',
        current: '1.0.0',
        storage: dir,
        publicKey: base64Encode((await newKey.extractPublicKey()).bytes),
        additionalPublicKeys: [public],
        revokedPublicKeys: {public},
        feed: Uri.https('example.org', '/feed.json'),
        client: MockClient(
          (r) async => http.Response.bytes(server['update.json']!, 200),
        ),
      );
      addTearDown(updater.dispose);
      await expectLater(updater.check(), throwsFormatException);
      await publish('1.2.1', signer: newKey);
      expect((await updater.check())!.release.version, '1.2.1');
    },
  );
  test('a hung EVC worker times out, recovers last good logic and unblocks the caller', () async {
    Future<void> patch(String version, String source) async {
      final bytes = compileLogic({
        'patch': {'main.dart': source},
      });
      await publish(version, bytes: bytes);
      await stage(kit);
    }

    Future<LoadedModule<int>?> run() => kit.bootLogic(
      arguments: {'number': 7},
      validate: (value) => value as int,
      timeout: const Duration(seconds: 1),
    );
    await patch('1.1.0', 'int main(int number) => number * 3;');
    expect((await run())?.value, 21);
    await kit.confirm();
    await patch(
      '1.2.0',
      'int main(int number) { while (number > 0) { number++; } return number; }',
    );
    final rollback = kit.events.firstWhere((e) => e.phase == Phase.rollback);
    final result = await run();
    expect(result?.version, '1.1.0');
    expect(result?.trial, isFalse);
    expect((await rollback).error, isA<TimeoutException>());
    expect(await kit.check(), isNull);
  });

  test(
    'GitHub pins all assets to the highest published matching SemVer tag',
    () async {
      final entries = <Map<String, dynamic>>[];
      void add(
        String tag, {
        bool draft = false,
        bool pre = false,
        String name = 'stable.json',
      }) {
        entries.add({
          'tag_name': tag,
          'draft': draft,
          'prerelease': pre,
          'assets': [
            {
              'name': name,
              'state': 'uploaded',
              'browser_download_url': 'https://untrusted.invalid/a',
            },
          ],
        });
      }

      add('v2.1.0');
      add('v3.0.0', draft: true);
      add('v2.0.0');
      add('v4.0.0', name: 'other.json');
      add('v2.3.0-beta.1', pre: true);
      add('v9.9.9-beta.1');
      add('../unsafe');
      add('build');
      await publish('2.1.0');
      final seen = <String>[];
      final source = GitHubReleases(
        owner: 'org',
        repository: 'app',
        manifest: 'stable.json',
      );
      final client = MockClient((request) async {
        final url = request.url;
        seen.add(url.toString());
        if (url.host == 'api.github.com') {
          return http.Response(jsonEncode(entries), 200);
        }
        return http.Response.bytes(
          server[url.path.endsWith('.json') ? 'update.json' : 'main.evc']!,
          200,
        );
      });
      final github = UpdateKit(
        app: 'demo',
        target: 'macos-arm64',
        abi: 'A',
        channel: 'stable',
        current: '1.0.0',
        github: source,
        storage: dir,
        publicKey: public,
        client: client,
      );
      addTearDown(github.dispose);
      final offer = await github.check();
      add('v2.2.0');
      await github.download(offer!);
      expect(seen, [
        'https://api.github.com/repos/org/app/releases',
        'https://github.com/org/app/releases/download/v2.1.0/stable.json',
        'https://github.com/org/app/releases/download/v2.1.0/main.evc',
      ]);
      await expectLater(github.check(), throwsFormatException);
      expect(await boot(github), '2.1.0');
      expect(
        () => GitHubReleases(
          owner: '../demo',
          repository: 'app',
          manifest: 'stable.json',
        ),
        throwsFormatException,
      );
    },
  );

  test('staged rollout bucket persists across base version changes', () async {
    UpdateKit install(String version) {
      final k = UpdateKit(
        app: 'demo',
        target: 'macos-arm64',
        abi: 'A',
        channel: 'stable',
        current: version,
        feed: Uri.parse('${base}update.json'),
        storage: dir,
        publicKey: public,
      );
      addTearDown(k.dispose);
      return k;
    }

    final simultaneous = await Future.wait([
      for (var i = 0; i < 16; i++) install('1.0.$i').installationCohort(),
    ]);
    final bucket = simultaneous.first;
    expect(simultaneous, everyElement(bucket));
    expect(bucket, inInclusiveRange(0, 99));
    expect(await install('2.0.0').installationCohort(), bucket);
    final file = dir.listSync().whereType<File>().singleWhere(
      (f) => f.path.endsWith('.cohort'),
    );
    await file.writeAsString('100');
    await expectLater(
      install('2.1.0').installationCohort(),
      throwsFormatException,
    );
    await file.writeAsString('42');
    expect(await install('2.2.0').installationCohort(), 42);
  });
  test('payload budget rejects a whole file before the first GET', () async {
    await publish('2.0.0');
    final offer = (await kit.check())!;
    await expectLater(
      kit.download(offer, maxTransferBytes: -1),
      throwsArgumentError,
    );
    await expectLater(
      kit.download(offer, maxTransferBytes: 4),
      throwsA(
        isA<TransferLimitException>()
            .having((e) => e.limit, 'limit', 4)
            .having((e) => e.committed, 'committed', 0)
            .having((e) => e.requested, 'requested', 5),
      ),
    );
    expect(hits, ['update.json']);
    expect((await kit.downloadCacheUsage()).temporaryFiles, 0);
    expect((await kit.recoveryStatus()).pending, isNull);
    await kit.download(offer, maxTransferBytes: 5);
    expect(hits, ['update.json', 'main.evc']);
    expect(await boot(kit), '2.0.0');
  });

  test('retry only releases the unread portion of the response', () async {
    await publish('2.0.0');
    var calls = 0;
    final client = host(
      client: MockClient((request) async {
        if (request.url.path.endsWith('.json')) {
          return http.Response.bytes(server['update.json']!, 200);
        }
        calls++;
        return http.Response.bytes(
          calls == 1 ? [1, 2] : server['main.evc']!,
          200,
        );
      }),
    );
    final offer = (await client.check())!;
    await expectLater(
      client.download(offer, maxTransferBytes: 6),
      throwsA(
        isA<TransferLimitException>().having(
          (e) => e.committed,
          'committed',
          2,
        ),
      ),
    );
    expect(calls, 1);
    await client.download(offer, maxTransferBytes: 5);
    expect(calls, 2);
    expect(await boot(client), '2.0.0');
  });

  for (final scenario in ['ignored', 'parallel', 'exact']) {
    test(
      'transfer budget covers range requests and full fallback: $scenario',
      () async {
        const length = ContentChunk.minimum;
        final data = Uint8List(3 * length)..fillRange(length, 2 * length, 1);
        final asset = Artifact(
          'new.AppImage',
          data.length,
          sha256.convert(data).toString(),
          chunks: [
            for (var i = 0; i < 3; i++)
              ContentChunk(
                length,
                sha256
                    .convert(
                      Uint8List.sublistView(data, i * length, (i + 1) * length),
                    )
                    .toString(),
              ),
          ],
        );
        final wire = await Release(
          app: 'demo',
          target: 'linux-x64',
          channel: 'stable',
          version: '2.0.0',
          installer: asset,
        ).sign(key);
        final ranges = <String?>[];
        final client = host(
          target: 'linux-x64',
          client: MockClient((request) async {
            if (request.url.path.endsWith('.json')) {
              return http.Response(wire, 200);
            }
            final range = request.headers['range'];
            ranges.add(range);
            if (range == null || scenario == 'ignored') {
              return http.Response.bytes(data, 200);
            }
            final start = range.startsWith('bytes=0-') ? 0 : length;
            return http.Response.bytes(
              data.sublist(start, start + length),
              206,
              headers: {
                'content-range':
                    'bytes $start-${start + length - 1}/${data.length}',
              },
            );
          }),
        );
        final offer = (await client.check())!;
        final task = client.download(
          offer,
          maxTransferBytes: 2 * length - (scenario == 'parallel' ? 1 : 0),
        );
        if (scenario == 'exact') {
          await task;
          expect(ranges, hasLength(2));
          expect(client.lastEvent!.transferred, 2 * length);
          expect(await client.pendingInstaller(), isNotNull);
        } else {
          await expectLater(task, throwsA(isA<TransferLimitException>()));
          expect(await client.pendingInstaller(), isNull);
          expect((await client.downloadCacheUsage()).temporaryFiles, 0);
          if (scenario == 'parallel') {
            expect(ranges.length, lessThanOrEqualTo(1));
          }
        }
        expect(ranges, isNot(contains(null)));
        if (scenario == 'ignored') {
          ranges.clear();
          await client.download(
            offer,
            useDifferential: false,
            maxTransferBytes: data.length,
          );
          expect(ranges, [null]);
          expect(await client.pendingInstaller(), isNotNull);
        }
      },
    );
  }
  test(
    'reassemble reordered blocks completely offline after the offer',
    () async {
      final a = List.filled(Artifact.blockSize, 4);
      final b = List.filled(Artifact.blockSize, 5);
      final seed = await File('${dir.path}/old.AppImage')
          .writeAsBytes([...a, ...b]);
      final desired = await File('${dir.path}/new.AppImage')
          .writeAsBytes([...b, ...a, ...a]);
      final asset = await Artifact.fromFile(desired, differential: true);
      server['update.json'] = utf8.encode(
        await Release(
          app: 'demo',
          channel: 'stable',
          target: 'linux-x64',
          version: '3.0.0',
          installer: asset,
        ).sign(key),
      );
      final client = host(target: 'linux-x64');
      final update = await client.check();
      server.clear();
      await client.download(update!, reuseFrom: seed, maxTransferBytes: 0);
      expect((await client.pendingInstaller())?.version, '3.0.0');
      expect(hits, ['update.json']);
    },
  );
}

// Simulate an existing file which cannot be opened, leaving type checks
// and all unrelated reads and writes on the real temporary filesystem.
class _Unreadable implements File {
  @override
  final String path;
  _Unreadable(this.path);

  @override
  Future<int> length() async => throw const FileSystemException('Busy');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<T> _failReads<T>(String suffix, Future<T> Function() body) {
  final parent = Zone.current;
  return IOOverrides.runZoned(
    body,
    createFile: (path) {
      if (path.endsWith(suffix)) return _Unreadable(path);
      return parent.run(() => File(path));
    },
  );
}

class _WaitingSeed extends _Unreadable {
  _WaitingSeed(super.path);
  final reading = Completer<void>();
  final resume = Completer<void>();
  @override
  Future<bool> exists() => File(path).exists();

  @override
  Future<int> length() async {
    if (!reading.isCompleted) reading.complete();
    await resume.future;
    return File(path).length();
  }
}
