// Store identity, consent, lifecycle, and resource boundary checks.
import 'dart:async';
import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/overlay.dart';
import 'package:flutter_update_kit/setup.dart';
import 'package:flutter_update_kit/src/platform_contract.dart'
    show MetadataReader;
import 'package:flutter_update_kit/src/store_driver.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Driver extends PlatformDriver {
  final bool mandatory;
  _Driver({this.mandatory = false});
  int checks = 0, starts = 0;
  bool accept = true;
  String? build;
  @override
  Future<PlatformOffer?> check() async {
    checks++;
    return starts > 0 && accept
        ? null
        : PlatformOffer('2', mandatory: mandatory, build: build);
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    starts++;
    return accept;
  }
}

class _ReentrantDriver extends _Driver {
  late PlatformUpdates updates;
  late Future<PlatformOffer?> nestedCheck;
  late Future<bool> nestedApply;

  @override
  Future<PlatformOffer?> check() {
    final result = super.check();
    if (checks == 1) nestedCheck = updates.check();
    return result;
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) {
    final result = super.apply(offer, immediate: immediate);
    if (starts == 1) {
      nestedApply = updates.apply(expected: offer, immediate: immediate);
    }
    return result;
  }
}

class _ClosingDriver extends _Driver implements InstallerStaging {
  final pending = Completer<void>();
  bool blockCheck = false;
  int disposals = 0;

  @override
  Future<PlatformOffer?> check() async {
    if (blockCheck) await pending.future;
    return const PlatformOffer('2');
  }

  @override
  Future<bool> stage(PlatformOffer offer) async {
    await pending.future;
    throw StateError('Transfer cancelled');
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    await pending.future;
    return false;
  }

  @override
  void dispose() => disposals++;
}

class _PreviewDriver extends _Driver {
  @override
  Future<PlatformOffer?> check() async => PlatformOffer(
    '2',
    notes: 'Release notes',
    totalBytes: 40 * 1024 * 1024,
    estimatedDownloadBytes: ++checks == 1 ? 1536 * 1024 : 0,
  );
}

class _StagingDriver extends _Driver implements InstallerStaging {
  int downloads = 0;

  @override
  Future<PlatformOffer?> check() async {
    checks++;
    return starts == 0
        ? PlatformOffer('2', phase: downloads > 0 ? 'ready' : 'idle')
        : null;
  }

  @override
  Future<bool> stage(PlatformOffer offer) async {
    expect(offer.phase, 'idle');
    downloads++;
    return true;
  }
}

class _FullDriver extends _Driver {
  @override
  Future<PlatformOffer?> check() async {
    checks++;
    if (starts > 1) return null;
    return PlatformOffer(
      '2',
      totalBytes: 40 * 1024 * 1024,
      requiresFullDownload: starts == 1,
      estimatedDownloadBytes: starts == 0 ? 1024 : 40 * 1024 * 1024,
    );
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    expect(offer.requiresFullDownload, starts == 1);
    return ++starts == 2;
  }
}

class _LimitedDriver extends _Driver implements CheckCooldown {
  @override
  Duration checkCooldown = Duration.zero;
}

class _BusyFeed extends _LimitedDriver {
  @override
  Future<PlatformOffer?> check() async {
    checks++;
    checkCooldown = const Duration(minutes: 3);
    throw StateError('Private information');
  }
}

class _ThrottledDriver extends _LimitedDriver {
  @override
  Future<PlatformOffer?> check() async {
    checks++;
    return checks == 1 ? const PlatformOffer('2', mandatory: true) : null;
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    starts++;
    checkCooldown = const Duration(seconds: 30);
    throw StateError('Busy');
  }
}

class _DeadlineDriver extends _LimitedDriver {
  final bool withdrawn;
  _DeadlineDriver(this.withdrawn);

  @override
  Future<PlatformOffer?> check() async {
    if (++checks == 1) {
      return PlatformOffer(
        '2',
        mandatoryAfter: DateTime.now().add(const Duration(seconds: 5)),
      );
    }
    return withdrawn ? null : const PlatformOffer('2', mandatory: true);
  }
}

class _ProgressDriver extends _Driver {
  final StreamController<StoreProgress> events;
  _ProgressDriver({bool single = false})
    : events = single
          ? StreamController<StoreProgress>()
          : StreamController<StoreProgress>.broadcast();
  bool offline = false;
  String phase = 'downloading';
  @override
  Stream<StoreProgress> get progress => events.stream;
  @override
  Future<PlatformOffer?> check() async {
    if (offline) throw StateError('Offline');
    return PlatformOffer('5', phase: phase, mandatory: true);
  }

  void emit(String phase, int bytes, int total) {
    events.add((phase: phase, bytes: bytes, total: total, error: 0));
  }

  @override
  void dispose() => unawaited(events.close());
}

class _Controlled extends _ProgressDriver implements DownloadControl {
  final done = Completer<bool>();
  @override
  bool get canCancelDownload => starts == 1 && !done.isCompleted;
  @override
  bool cancelDownload() {
    if (!canCancelDownload) return false;
    done.complete(false);
    return true;
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) {
    starts++;
    return done.future;
  }
}

class _Pausable extends _Controlled implements PausableDownload {
  @override
  bool get canPauseDownload => canCancelDownload;

  @override
  bool canResumeDownload = false;

  @override
  bool pauseDownload() {
    if (!canPauseDownload) return false;
    canResumeDownload = true;
    done.complete(false);
    return true;
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    if (!canResumeDownload) return super.apply(offer, immediate: immediate);
    starts++;
    canResumeDownload = false;
    return false;
  }
}

void main() {
  testWidgets('reopening uses elapsed time, including an overdue interval', (
    tester,
  ) async {
    final now = DateTime.now().toUtc();
    for (final elapsed in [10, 35]) {
      final last = now.subtract(Duration(minutes: elapsed));
      final history = CheckHistory(resumeSchedule: true, save: (_) async {});
      history.record(last, last, current: true);
      final driver = _Driver();
      final session = FlutterUpdateKit.setup(
        version: '1',
        updates: PlatformUpdates.withDriver(driver),
        history: history,
        checkInterval: const Duration(minutes: 30),
      );
      await tester.pump();
      if (elapsed < 30) {
        expect(driver.checks, 0);
        expect(
          session.status.nextCheck!.difference(now).inMinutes,
          inInclusiveRange(19, 20),
        );
        await tester.pump(const Duration(minutes: 20));
      }
      expect(driver.checks, 1);
      await session.close();
    }
  });

  for (final provider in [false, true]) {
    testWidgets(
      'restore the remaining poll interval only after a current result, provider=$provider',
      (tester) async {
        String? saved;
        CheckHistory reopen() => CheckHistory(
          resumeSchedule: true,
          initial: saved,
          save: (value) async => saved = value,
        );

        final first = FlutterUpdateKit.setup(
          version: '1',
          updates: PlatformUpdates.withDriver(_Driver()..starts = 1),
          checkOnStart: false,
          history: reopen(),
        );
        expect(await first.check(), isNull);
        await first.close();
        final history = reopen();
        expect(history.resumeFrom, isNotNull);
        final driver = _Driver();
        final session = PlatformUpdates.withDriver(driver);
        Widget page(Duration interval) => MaterialApp(
          home: UpdateKitProvider(
            version: '1',
            history: history,
            updates: session,
            checkInterval: interval,
            child: const Text('Host'),
          ),
        );
        const original = Duration(hours: 1);
        const revised = Duration(minutes: 5);
        if (provider) {
          await tester.pumpWidget(page(original));
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          expect(session.status.nextCheck, isNull);
          await tester.pump(const Duration(seconds: 2));
          expect(driver.checks, 0);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
        } else {
          FlutterUpdateKit.setup(
            version: '1',
            updates: session,
            history: history,
            checkInterval: original,
          );
          await tester.pump();
        }
        expect(driver.checks, 0);
        expect(
          session.status.nextCheck!.difference(history.resumeFrom!).inSeconds,
          closeTo(original.inSeconds, 1),
        );
        if (provider) {
          await tester.pumpWidget(page(revised));
        } else {
          session.setCheckInterval(revised);
        }
        expect(
          session.status.nextCheck!.difference(history.resumeFrom!).inSeconds,
          closeTo(revised.inSeconds, 1),
        );
        await tester.pump(const Duration(minutes: 4));
        expect(driver.checks, 0);
        await tester.pump(const Duration(minutes: 1));
        expect(driver.checks, 1);
        expect(session.available?.version, '2');
        await tester.pumpWidget(const SizedBox());
        await session.close();

        // An outstanding offer must not be hidden by the interval.
        final nextDriver = _Driver();
        final next = FlutterUpdateKit.setup(
          version: '1',
          updates: PlatformUpdates.withDriver(nextDriver),
          history: reopen(),
          checkInterval: original,
        );
        expect(next.available, isNull);
        await tester.pump();
        expect(nextDriver.checks, 1);
        await next.close();
      },
    );
  }

  testWidgets(
    'restore a bounded cooldown, without restoring error or consent',
    (tester) async {
      String? saved;
      CheckHistory reopen({bool enabled = true}) => CheckHistory(
        resumeSchedule: enabled,
        initial: saved,
        save: (value) async => saved = value,
      );
      final first = FlutterUpdateKit.setup(
        version: '1',
        updates: PlatformUpdates.withDriver(_BusyFeed()),
        checkOnStart: false,
        history: reopen(),
      );
      await expectLater(first.check(), throwsStateError);
      await first.close();
      expect(saved, isNot(contains('Private')));
      final disabled = reopen(enabled: false);
      expect(disabled.lastAttempt, isNotNull);
      expect(disabled.retryAt, isNull);
      final driver = _Driver();
      final session = FlutterUpdateKit.setup(
        version: '1',
        updates: PlatformUpdates.withDriver(driver),
        history: reopen(),
      );
      await tester.pump();
      expect(session.status.error, isNull);
      expect(session.status.retryAt, isNotNull);
      expect(session.status.nextCheck, isNotNull);
      expect(session.available, isNull);
      await tester.pump(const Duration(minutes: 2));
      expect(driver.checks, 0);
      await tester.pump(const Duration(minutes: 1));
      expect(driver.checks, 1);
      expect(session.status.retryAt, isNull);
      expect(session.status.nextCheck, isNull);
      await session.close();
    },
  );

  testWidgets(
    'a persisted hint cannot enable polling or prevent a manual check',
    (tester) async {
      final now = DateTime.now();
      final history = CheckHistory(resumeSchedule: true, save: (_) async {});
      history.record(now, null, retryAt: now.add(const Duration(days: 100)));
      expect(history.retryAt!.difference(now).inSeconds, closeTo(86400, 1));
      final driver = _Driver();
      final manual = FlutterUpdateKit.setup(
        version: '1',
        updates: PlatformUpdates.withDriver(driver),
        checkOnStart: false,
        history: history,
      );
      await tester.pump(const Duration(days: 1));
      expect(driver.checks, 0);
      expect(manual.status.nextCheck, isNull);
      expect(await manual.check(), isNotNull);
      expect(manual.status.retryAt, isNull);
      expect(manual.status.nextCheck, isNull);
      await manual.close();
    },
  );

  for (final disposeEarly in [false, true]) {
    testWidgets(
      'headless setup defers a shared check and suppresses late callbacks, disposed=$disposeEarly',
      (tester) async {
        final driver = _PendingSetup();
        final seen = <Object?>[];
        final session = FlutterUpdateKit.setup(
          version: '1.0.0',
          updates: PlatformUpdates.withDriver(driver),
          onChecked: seen.add,
          onError: seen.add,
        );
        addTearDown(session.dispose);
        expect(driver.checks, 0);
        await tester.pumpWidget(const SizedBox());
        expect(driver.checks, 1);
        final repeated = session.check();
        final result = expectLater(
          repeated,
          disposeEarly ? throwsStateError : completion(isA<PlatformOffer>()),
        );
        expect(driver.checks, 1);
        if (disposeEarly) session.dispose();
        driver.pending.complete(const PlatformOffer('2.0.0'));
        await tester.pump();
        await result;
        expect(seen, disposeEarly ? isEmpty : [session.available]);
        await session.close();
        expect(driver.disposed, 1);
      },
    );
  }

  testWidgets('provider ignores results from replaced and unmounted sessions', (
    tester,
  ) async {
    final errors = <Object>[];
    final drivers = List.generate(3, (_) => _PendingSetup());
    for (final driver in drivers) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UpdateKitProvider(
              version: '1',
              updates: PlatformUpdates.withDriver(driver),
              onError: errors.add,
              child: const Text('Host'),
            ),
          ),
        ),
      );
      expect(driver.checks, 1);
    }
    drivers.first.pending.complete(const PlatformOffer('old'));
    drivers[1].pending.completeError(StateError('late'));
    await tester.pumpAndSettle();
    expect(find.text('Update old'), findsNothing);
    expect(find.text('Host'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    drivers.last.pending.complete(const PlatformOffer('unmounted'));
    await tester.pump();
    expect(errors, isEmpty);
    expect(drivers.map((d) => d.disposed), [1, 1, 1]);
  });

  for (final stale in [false, true]) {
    testWidgets(
      'provider requires fresh approval after save veto or replacement, stale=$stale',
      (tester) async {
        final driver = _Driver()..build = '201';
        final session = PlatformUpdates.withDriver(driver);
        final saved = Completer<bool>();
        var saves = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UpdateKitProvider(
                version: '1',
                updates: session,
                beforeApply: () async =>
                    ++saves == 1 ? await saved.future : true,
                child: const Text('Host'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Update'));
        await tester.pump();
        if (stale) {
          driver.build = '202';
          await session.check();
        }
        saved.complete(stale);
        await tester.pumpAndSettle();
        expect(driver.starts, 0);
        expect(
          find.text(stale ? 'Update 2 (202)' : 'Update 2 (201)'),
          findsOneWidget,
        );
        await tester.tap(find.text('Update'));
        await tester.pumpAndSettle();
        expect(saves, 2);
        expect(driver.starts, 1);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  test('status tracks separate download and restart consent', () async {
    final driver = _StagingDriver();
    final session = PlatformUpdates.withDriver(driver, version: '1');
    final log = session.statuses.toList();
    expect(session.status.currentVersion, '1');
    expect(session.status.lastAttempt, isNull);
    expect(session.status.lastSuccess, isNull);
    expect(session.status.pendingRestart, isNull);
    final offer = (await session.check())!;
    expect(session.status.offeredVersion, '2');
    expect(session.status.pendingRestart, isFalse);
    expect(await session.stage(expected: offer), isTrue);
    expect(session.status.pendingRestart, isTrue);
    expect(session.status.offer, isNull);
    final ready = (await session.check())!;
    expect(session.status.pendingRestart, isTrue);
    expect(await session.apply(expected: ready), isTrue);
    expect(session.status.pendingRestart, isNull);
    expect(session.status.lastSuccess!.isUtc, isTrue);
    await session.close();
    expect(session.status.operation, PlatformOperation.closed);
    expect((await log).map((s) => s.operation), [
      PlatformOperation.checking,
      PlatformOperation.idle,
      PlatformOperation.staging,
      PlatformOperation.idle,
      PlatformOperation.checking,
      PlatformOperation.idle,
      PlatformOperation.applying,
      PlatformOperation.idle,
    ]);
  });

  test(
    'status and progress share the same driver subscription and preserve zero',
    () async {
      final driver = _ProgressDriver(single: true);
      final session = PlatformUpdates.withDriver(driver);
      addTearDown(session.dispose);
      final log = session.statuses.toList();
      final samples = session.progress.toList();
      await session.check();
      final success = session.status.lastSuccess;
      expect(success, isNotNull);
      expect(session.status.fraction, isNull);
      expect(session.status.bytesPerSecond, isNull);
      driver.emit('downloading', 0, 15);
      await Future<void>.delayed(Duration.zero);
      expect(session.status.fraction, 0);
      expect(session.status.bytesPerSecond, isNull);
      driver.emit('downloading', 5, 15);
      await Future<void>.delayed(Duration.zero);
      expect(session.status.fraction, closeTo(1 / 3, 0.001));
      driver.offline = true;
      await expectLater(session.check(), throwsStateError);
      expect(session.status.error, isA<StateError>());
      expect(session.status.lastSuccess, success);
      expect(session.status.offer, isNull);
      expect(session.status.fraction, isNull);
      driver.offline = false;
      await session.check();
      expect(session.status.error, isNull);
      await session.close();
      expect((await log).where((s) => s.error != null), hasLength(1));
      expect(await samples, hasLength(2));
    },
  );

  testWidgets(
    'headless checks wait for the first frame and reschedule after settlement',
    (tester) async {
      final driver = _PendingSetup();
      final seen = <Object?>[];
      final session = FlutterUpdateKit.setup(
        version: '1',
        updates: PlatformUpdates.withDriver(driver),
        checkOnStart: false,
        checkInterval: const Duration(seconds: 10),
        onChecked: seen.add,
        onError: seen.add,
      );
      expect(session.status.nextCheck, isNull);
      await tester.pump();
      expect(driver.checks, 0);
      expect(session.status.nextCheck?.isUtc, isTrue);
      session.setCheckInterval(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 2));
      expect(driver.checks, 1);
      expect(session.status.nextCheck, isNull);
      session.setCheckInterval(const Duration(seconds: 3));
      await tester.pump(const Duration(minutes: 1));
      expect(driver.checks, 1);
      driver.pending.complete(const PlatformOffer('2'));
      await tester.pump();
      expect(session.status.nextCheck, isNotNull);
      expect(seen, [session.available]);
      await tester.pump(const Duration(seconds: 2));
      expect(driver.checks, 1);
      await tester.pump(const Duration(seconds: 1));
      expect(driver.checks, 2);
      expect(seen, hasLength(2));
      expect(
        () => session.setCheckInterval(Duration.zero),
        throwsArgumentError,
      );
      session.setCheckInterval(null);
      expect(session.status.nextCheck, isNull);
      await tester.pump(const Duration(minutes: 1));
      expect(driver.checks, 2);
      session.setCheckInterval(const Duration(seconds: 1));
      session.dispose();
      expect(session.status.nextCheck, isNull);
      await tester.pump(const Duration(seconds: 2));
      expect(driver.checks, 2);
    },
  );

  testWidgets('a handoff and a retry deadline defer the next automatic check', (
    tester,
  ) async {
    final driver = _ThrottledDriver();
    final session = FlutterUpdateKit.setup(
      version: '1',
      updates: PlatformUpdates.withDriver(driver),
      checkInterval: const Duration(seconds: 2),
    );
    addTearDown(session.dispose);
    await tester.pump();
    await tester.pump();
    expect(driver.checks, 1);
    await expectLater(session.apply(), throwsStateError);
    expect(session.status.retryAt, isNotNull);
    expect(
      session.status.nextCheck!.difference(DateTime.now()).inSeconds,
      inInclusiveRange(28, 30),
    );
    await tester.pump(const Duration(seconds: 29));
    expect(driver.checks, 1);
    driver.checkCooldown = const Duration(seconds: 5);
    await tester.pump(const Duration(seconds: 1));
    expect(driver.checks, 1);
    driver.checkCooldown = Duration.zero;
    await tester.pump(const Duration(seconds: 5));
    expect(driver.checks, 2);
    expect(session.status.error, isNull);
    expect(session.status.retryAt, isNull);
    session.dispose();
  });

  testWidgets('a slow apply holds polling until its own future completes', (
    tester,
  ) async {
    final driver = _Controlled()..phase = 'idle';
    final seen = <Object?>[];
    final session = FlutterUpdateKit.setup(
      version: '1',
      updates: PlatformUpdates.withDriver(driver),
      checkInterval: const Duration(seconds: 1),
      onChecked: seen.add,
      onError: seen.add,
    );
    await tester.pump();
    await tester.pump();
    final apply = session.apply();
    await tester.pump(const Duration(minutes: 1));
    expect(seen, hasLength(1));
    expect(session.status.nextCheck, isNull);
    expect(session.cancelDownload(), isTrue);
    expect(await apply, isFalse);
    driver.offline = true;
    await tester.pump(const Duration(seconds: 1));
    expect(seen.last, isA<StateError>());
    expect(session.status.error, same(seen.last));
    session.dispose();
  });

  testWidgets(
    'the provider owns the deadline and suspends it outside the foreground',
    (tester) async {
      final driver = _Driver();
      final session = PlatformUpdates.withDriver(driver);
      Widget page(int seconds) => MaterialApp(
        home: Scaffold(
          body: UpdateKitProvider(
            version: '1',
            updates: session,
            checkInterval: Duration(seconds: seconds),
            child: const Text('Host'),
          ),
        ),
      );
      await tester.pumpWidget(page(15));
      await tester.pumpAndSettle();
      expect(session.status.nextCheck, isNotNull);
      expect(
        () => session.setCheckInterval(const Duration(seconds: 2)),
        throwsStateError,
      );
      await tester.pumpWidget(page(3));
      await tester.pump(const Duration(seconds: 3));
      expect(driver.checks, 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(session.status.nextCheck, isNull);
      await tester.pump(const Duration(minutes: 1));
      expect(driver.checks, 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(driver.checks, 3);
      await tester.pumpWidget(const SizedBox());
      expect(session.status.nextCheck, isNull);
    },
  );

  testWidgets('a deferred startup check retains its original owner', (
    tester,
  ) async {
    final driver = _LimitedDriver()..checkCooldown = const Duration(seconds: 5);
    final original = <PlatformOffer?>[];
    final replacement = <PlatformOffer?>[];
    final session = FlutterUpdateKit.setup(
      version: '1',
      updates: PlatformUpdates.withDriver(driver),
      onChecked: original.add,
    );
    addTearDown(session.dispose);
    await tester.pump();
    final deadline = session.status.nextCheck;
    expect(deadline, isNotNull);
    expect(driver.checks, 0);
    expect(
      () => FlutterUpdateKit.setup(
        version: '1',
        updates: session,
        checkOnStart: false,
        onChecked: replacement.add,
      ),
      throwsStateError,
    );
    expect(session.status.nextCheck, deadline);
    driver.checkCooldown = Duration.zero;
    await tester.pump(const Duration(seconds: 5));
    expect(driver.checks, 1);
    expect(original, [session.available]);
    expect(replacement, isEmpty);
    expect(session.status.nextCheck, isNull);
  });

  testWidgets('disposing before the first frame keeps setup offline', (
    tester,
  ) async {
    final driver = _PendingSetup();
    final session = FlutterUpdateKit.setup(
      version: '1.0.0',
      updates: PlatformUpdates.withDriver(driver),
    );
    session.dispose();
    await tester.pumpWidget(const SizedBox());
    expect(driver.checks, 0);
    expect(driver.disposed, 1);
  });

  for (final action in ['check', 'stage', 'apply']) {
    test(
      'close drains $action exactly once and preserves its result',
      () async {
        final driver = _ClosingDriver();
        final updates = PlatformUpdates.withDriver(driver);
        final offer = (await updates.check())!;
        driver.blockCheck = true;
        final result = switch (action) {
          'check' => expectLater(updates.check(), throwsStateError),
          'stage' => expectLater(
            updates.stage(expected: offer),
            throwsStateError,
          ),
          _ => expectLater(updates.apply(expected: offer), completion(isFalse)),
        };
        var closed = false;
        final closing = updates.close();
        final observed = closing.then((_) => closed = true);
        updates.dispose();
        expect(updates.close(), same(closing));
        await expectLater(updates.check(), throwsStateError);
        await expectLater(updates.apply(), throwsStateError);
        expect(updates.available, isNull);
        expect(closed, isFalse);
        expect(driver.disposals, 1);
        driver.pending.complete();
        await observed;
        await result;
        expect(closed, isTrue);
        expect(updates.available, isNull);
      },
    );
  }

  for (final immediate in [true, false]) {
    test(
      'synchronous reentry shares only matching requests, immediate=$immediate',
      () async {
        final driver = _ReentrantDriver();
        final updates = driver.updates = PlatformUpdates.withDriver(driver);
        addTearDown(updates.dispose);
        final checking = updates.check();
        expect(driver.nestedCheck, same(checking));
        final offer = (await checking)!;
        expect(driver.checks, 1);
        final applying = updates.apply(expected: offer, immediate: immediate);
        expect(driver.nestedApply, same(applying));
        await expectLater(
          updates.apply(expected: offer, immediate: !immediate),
          throwsStateError,
        );
        expect(await applying, isTrue);
        expect(driver.starts, 1);
        expect(updates.available, isNull);
      },
    );
  }

  test(
    'unsupported drivers cannot turn a staging request into an install',
    () async {
      final driver = _Driver();
      final updates = PlatformUpdates.withDriver(driver);
      addTearDown(updates.dispose);
      final offer = (await updates.check())!;
      expect(updates.supportsStaging, isFalse);
      await expectLater(updates.stage(expected: offer), throwsStateError);
      expect(driver.starts, 0);
      expect(updates.available, same(offer));
    },
  );

  for (final later in [true, false]) {
    testWidgets('download leaves the host open, restart deferred=$later', (
      tester,
    ) async {
      final driver = _StagingDriver();
      final updates = PlatformUpdates.withDriver(driver);
      addTearDown(updates.dispose);
      final labels = later
          ? UpdatePromptLabels.ptBR
          : const UpdatePromptLabels();
      var saves = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: UpdatePrompt(
            updates: updates,
            labels: labels,
            separateDownload: true,
            beforeApply: () async {
              saves++;
              return true;
            },
            child: const Text('Unsent draft'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.text(later ? 'Baixar atualização' : 'Download update'),
      );
      await tester.pumpAndSettle();
      expect(driver.downloads, 1);
      expect(driver.checks, 2);
      expect(driver.starts, 0);
      expect(saves, 0);
      expect(find.text(labels.restart), findsOneWidget);
      await tester.tap(find.text(later ? labels.later : labels.restart));
      await tester.pumpAndSettle();
      expect(find.text('Unsent draft'), findsOneWidget);
      expect(find.text(labels.restart), findsNothing);
      expect(driver.downloads, 1);
      expect(driver.starts, later ? 0 : 1);
      expect(saves, later ? 0 : 1);
    });
  }

  for (final pt in [true, false]) {
    testWidgets('full installer fallback requires a new tap pt=$pt', (
      tester,
    ) async {
      final driver = _FullDriver();
      final session = PlatformUpdates.withDriver(driver);
      addTearDown(session.dispose);
      final labels = pt ? UpdatePromptLabels.ptBR : const UpdatePromptLabels();
      await tester.pumpWidget(
        MaterialApp(
          home: UpdatePrompt(
            updates: session,
            labels: labels,
            child: const Text('Host'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('1 KiB.'), findsOneWidget);
      await tester.tap(find.text(labels.update));
      await tester.pumpAndSettle();
      expect(driver.starts, 1);
      expect(driver.checks, 2);
      expect(find.text(labels.update), findsNothing);
      expect(
        find.text(labels.downloadSize(40 << 20, 40 << 20)),
        findsOneWidget,
      );
      final button = find.text(
        pt ? 'Baixar instalador completo' : 'Download full installer',
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(driver.starts, 2);
      expect(button, findsNothing);
    });
    testWidgets('desktop preview is localized and refreshes on veto pt=$pt', (
      tester,
    ) async {
      final driver = _PreviewDriver()..accept = false;
      final session = PlatformUpdates.withDriver(driver);
      addTearDown(session.dispose);
      final labels = pt ? UpdatePromptLabels.ptBR : const UpdatePromptLabels();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UpdatePrompt(
              updates: session,
              labels: labels,
              child: const Text('Host'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Release notes'), findsOneWidget);
      expect(
        find.text(
          pt
              ? 'Download estimado de 1,5 MiB. O instalador completo tem 40 MiB.'
              : 'Estimated download of 1.5 MiB. Full installer size is 40 MiB.',
        ),
        findsOneWidget,
      );
      expect(driver.starts, 0);
      await tester.tap(find.text(labels.update));
      await tester.pumpAndSettle();
      expect(driver.checks, 2);
      expect(driver.starts, 1);
      expect(find.textContaining('0 B.'), findsOneWidget);
      expect(
        labels.downloadSize(1024, 1024),
        pt ? 'Download estimado de 1 KiB.' : 'Estimated download of 1 KiB.',
      );
    });
  }

  TestWidgetsFlutterBinding.ensureInitialized();
  for (final dispose in [false, true]) {
    test('metadata drops a stalled subscription, dispose = $dispose', () async {
      final listening = Completer<void>();
      final stalled = StreamController<List<int>>(onListen: listening.complete);
      final reader = MetadataReader(
        MockClient.streaming(
          (_, _) async => http.StreamedResponse(stalled.stream, 200),
        ),
        timeout: Duration(milliseconds: dispose ? 30000 : 100),
      );
      addTearDown(reader.dispose);
      final pending = reader.read(Uri.https('example.org', '/app.json'));
      await listening.future;
      if (dispose) reader.dispose();
      await expectLater(
        pending,
        throwsA(
          dispose
              ? isA<http.RequestAbortedException>()
              : isA<TimeoutException>(),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(stalled.hasListener, isFalse);
      await stalled.close();
    });
  }

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = StoreDriver.channel;
  final calls = <MethodCall>[];
  late Map<String, Object?> info;
  setUp(() {
    calls.clear();
    info = {
      'phase': 'idle',
      'version': '42',
      'flexible': true,
      'immediate': true,
      'priority': 4,
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'check') return info;
      if (call.method == 'identity') {
        return {
          'bundle': 'com.example.app',
          'version': '1.9',
          'systemVersion': '17.10.1',
        };
      }
      return true;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  for (final method in ['start', 'complete']) {
    test(
      'disposing during a Play $method lookup withdraws the same request',
      () async {
        final entered = Completer<int>();
        final reply = Completer<bool>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'check') {
            return {...info, 'phase': method == 'complete' ? 'ready' : 'idle'};
          }
          if (call.method == method) {
            entered.complete(call.arguments['request'] as int);
            return reply.future;
          }
          if (call.method == 'cancelOpen') {
            expect(call.arguments['request'], await entered.future);
            reply.complete(false);
            return null;
          }
          throw MissingPluginException();
        });
        final session = PlatformUpdates.withDriver(StoreDriver(true, 'BR'));
        addTearDown(session.dispose);
        await session.check();
        final applying = session.apply();
        await entered.future;
        session.dispose();
        expect(await applying.timeout(const Duration(seconds: 1)), isFalse);
      },
    );
  }
  for (final ready in [true, false]) {
    testWidgets(
      'Play lookup is withdrawn only once when leaving the foreground (ready=$ready)',
      (tester) async {
        final reply = Completer<bool>();
        int? opening;
        var cancellations = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'check') {
            return {...info, 'phase': ready ? 'ready' : 'idle'};
          }
          if (call.method == 'cancelOpen') {
            expect(call.arguments['request'], opening);
            cancellations++;
            reply.complete(false);
            return null;
          }
          expect(call.method, ready ? 'complete' : 'start');
          opening = call.arguments['request'] as int;
          return reply.future;
        });
        final session = PlatformUpdates.withDriver(StoreDriver(true, 'BR'));
        addTearDown(session.dispose);
        await session.check();
        final pending = session.apply();
        await tester.pump();
        expect(opening, isPositive);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(await pending, isFalse);
        expect(cancellations, 1);
      },
    );
  }

  testWidgets(
    'iOS revalidation cannot open a product after a pause and quick resume',
    (tester) async {
      var requests = 0;
      final stalled = Completer<http.Response>();
      final listing = http.Response(
        jsonEncode({
          'results': [
            {
              'bundleId': 'com.example.app',
              'kind': 'software',
              'version': '2.0',
              'trackId': 456,
            },
          ],
        }),
        200,
      );
      final session = PlatformUpdates.withDriver(
        StoreDriver(
          false,
          'BR',
          httpClient: MockClient((_) async {
            if (++requests == 2) return stalled.future;
            return listing;
          }),
        ),
      );
      addTearDown(session.dispose);
      await session.check();
      final pending = session.apply();
      await tester.pump();
      expect(requests, 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(await pending, isFalse);
      stalled.complete(listing);
      await tester.pump();
      expect(calls.where((e) => e.method == 'open'), isEmpty);
      await session.check();
      expect(await session.apply(), isTrue);
      expect(calls.where((e) => e.method == 'open'), hasLength(1));
    },
  );

  test('only one check and one accepted handoff per offer', () async {
    final driver = _Driver();
    final session = PlatformUpdates.withDriver(driver);
    await expectLater(session.apply(), throwsStateError);
    await Future.wait([session.check(), session.check()]);
    expect(driver.checks, 1);
    await Future.wait([session.apply(), session.apply()]);
    expect(driver.starts, 1);
    await expectLater(session.apply(), throwsStateError);
    final pending = session.check();
    session.dispose();
    await expectLater(pending, throwsStateError);
    await expectLater(session.check(), throwsStateError);
  });
  test(
    'Play flexible, immediate, interrupted, ready and refused modes',
    () async {
      final session = PlatformUpdates.withDriver(StoreDriver(true, 'BR'));
      addTearDown(session.dispose);
      expect((await session.check())!.priority, 4);
      await session.apply();
      expect(calls.last.arguments['version'], '42');
      expect(calls.last.arguments['immediate'], false);
      expect(calls.last.arguments['resume'], false);
      expect(calls.last.arguments['request'], isPositive);
      await session.check();
      await session.apply(immediate: true);
      expect(calls.last.arguments['immediate'], true);
      expect(calls.last.arguments['resume'], false);
      info['immediate'] = false;
      await session.check();
      await expectLater(session.apply(immediate: true), throwsStateError);
      info['resume'] = true;
      await session.check();
      await session.apply();
      expect(calls.last.arguments['immediate'], true);
      expect(calls.last.arguments['resume'], true);
      info['phase'] = 'ready';
      await session.check();
      await session.apply();
      expect(calls.last.method, 'complete');
      expect(calls.last.arguments['version'], '42');
      expect(calls.last.arguments['request'], isPositive);
      final next = session.progress.first;
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          const MethodCall('progress', {
            'phase': 'downloading',
            'bytes': 3,
            'total': 7,
            'error': 0,
          }),
        ),
        (_) {},
      );
      expect((await next).bytes, 3);
    },
  );
  test(
    'Play keeps active transfers even when new flows are disabled',
    () async {
      final session = PlatformUpdates.withDriver(StoreDriver(true, 'BR'));
      addTearDown(session.dispose);
      info.addAll({'immediate': false, 'flexible': false});
      for (final phase in ['idle', 'failed', 'cancelled']) {
        info['phase'] = phase;
        expect(await session.check(), isNull);
        await expectLater(session.apply(), throwsStateError);
      }
      for (final phase in ['downloading', 'installing', 'ready']) {
        info['phase'] = phase;
        expect((await session.check())?.phase, phase);
      }
      await session.apply();
      expect(calls.last.method, 'complete');
      info.addAll({'phase': 'idle', 'resume': true});
      await session.check();
      await session.apply();
      expect(calls.last.arguments['immediate'], isTrue);
    },
  );

  testWidgets(
    'Play rechecks eligibility and surfaces a missed ready event once',
    (tester) async {
      final session = PlatformUpdates.withDriver(StoreDriver(true, 'BR'));
      addTearDown(session.dispose);
      info.addAll({'immediate': false, 'flexible': false, 'priority': 5});
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UpdatePrompt(
              updates: session,
              require: (offer) => offer.priority >= 5,
              child: const Text('Host'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      Future<void> resume() async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
      }

      info.addAll({
        'phase': 'downloading',
        'priority': 1,
        'bytes': 1,
        'total': 2,
      });
      await resume();
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      await resume();
      expect(find.byType(AlertDialog), findsNothing);
      info['phase'] = 'ready';
      await resume();
      expect(find.text('Restart'), findsOneWidget);
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      await resume();
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls.every((call) => call.method == 'check'), isTrue);
    },
  );

  testWidgets(
    'Play resume displays a download snapshot and exposes staleness',
    (tester) async {
      info.addAll({
        'stalenessDays': 6,
        'phase': 'downloading',
        'bytes': 30,
        'total': 80,
      });
      final session = PlatformUpdates.withDriver(StoreDriver(true, 'BR'));
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UpdatePrompt(
              updates: session,
              require: (offer) => (offer.stalenessDays ?? 0) >= 5,
              child: const Text('Host'),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('Later'), findsNothing);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        0.375,
      );
      await expectLater(session.apply(), throwsStateError);
      expect(calls.where((e) => e.method == 'start'), isEmpty);
      info['resume'] = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tester.tap(find.text('Update'));
      await tester.pump();
      await tester.pump();
      final args = calls.singleWhere((e) => e.method == 'start').arguments;
      expect(args['version'], '42');
      expect(args['immediate'], true);
      expect(args['request'], isPositive);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'iOS accepts only the installed bundle in the selected storefront',
    () async {
      var version = '1.10';
      var bundle = 'com.example.app';
      final client = MockClient((r) async {
        expect(r.url.host, 'itunes.apple.com');
        expect(r.url.queryParameters['bundleId'], 'com.example.app');
        expect(r.url.queryParameters['country'], 'br');
        return http.Response(
          jsonEncode({
            'results': [
              {
                'kind': 'software',
                'bundleId': bundle,
                'version': version,
                'trackId': 456,
                'releaseNotes': 'Fixes',
              },
            ],
          }),
          200,
        );
      });
      final s = PlatformUpdates.withDriver(
        StoreDriver(false, 'BR', httpClient: client),
      );
      addTearDown(s.dispose);
      expect((await s.check())!.notes, 'Fixes');
      expect(calls.length, 1);
      await s.apply();
      expect(calls.last.method, 'open');
      expect(calls.last.arguments['id'], 456);
      expect(calls.last.arguments['request'], isPositive);
      version = '1.9.0';
      expect(await s.check(), isNull);
      bundle = 'com.example.foreign';
      await expectLater(s.check(), throwsStateError);
      await expectLater(s.apply(), throwsStateError);
    },
  );
  test(
    'iOS rechecks both numeric product and marketing version before presenting',
    () async {
      int id = 456;
      String version = '2.0';
      final session = PlatformUpdates.withDriver(
        StoreDriver(
          false,
          'BR',
          httpClient: MockClient(
            (_) async => http.Response(
              jsonEncode({
                'results': [
                  {
                    'kind': 'software',
                    'bundleId': 'com.example.app',
                    'version': version,
                    'trackId': id,
                  },
                ],
              }),
              200,
            ),
          ),
        ),
      );
      addTearDown(session.dispose);
      await session.check();
      id++;
      await expectLater(session.apply(), throwsStateError);
      await session.check();
      version = '2.1';
      await expectLater(session.apply(), throwsStateError);
      expect(calls.where((e) => e.method == 'open'), isEmpty);
      await session.check();
      expect(await session.apply(), isTrue);
      expect(calls.last.arguments['id'], id);
    },
  );

  test(
    'disposing an iOS session cancels only its pending product load',
    () async {
      final opened = Completer<int>();
      final result = Completer<bool>();
      var cancels = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'identity') {
          return {'bundle': 'com.example.app', 'version': '1.9'};
        }
        if (call.method == 'open') {
          opened.complete(call.arguments['request'] as int);
          return result.future;
        }
        if (call.method == 'cancelOpen') {
          expect(call.arguments['request'], await opened.future);
          cancels++;
          result.complete(false);
          return null;
        }
        throw MissingPluginException();
      });
      final session = PlatformUpdates.withDriver(
        StoreDriver(
          false,
          'BR',
          httpClient: MockClient(
            (_) async => http.Response(
              jsonEncode({
                'results': [
                  {
                    'kind': 'software',
                    'bundleId': 'com.example.app',
                    'version': '2.0',
                    'trackId': 456,
                  },
                ],
              }),
              200,
            ),
          ),
        ),
      );
      await session.check();
      final applying = session.apply();
      await opened.future;
      session.dispose();
      session.dispose();
      expect(await applying.timeout(const Duration(seconds: 1)), isFalse);
      expect(cancels, 1);
    },
  );

  test('iOS observes response time when the local clock differs', () async {
    var requested = 0;
    final session = PlatformUpdates.withDriver(
      StoreDriver(
        false,
        'BR',
        httpClient: MockClient((_) async {
          requested++;
          return http.Response(
            '',
            503,
            headers: {
              'Date': 'Wed, 21 Oct 2015 07:28:00 GMT',
              'Retry-After': 'Wed, 21 Oct 2015 07:33:00 GMT',
            },
          );
        }),
      ),
    );
    addTearDown(session.dispose);
    for (var i = 0; i < 2; i++) {
      await expectLater(session.check(), throwsA(isA<http.ClientException>()));
      expect(session.nextCheckDelay().inSeconds, inInclusiveRange(295, 300));
    }
    expect(requested, 1);
    expect(session.available, isNull);
    expect(calls.where((call) => call.method == 'open'), isEmpty);
  });

  test(
    'metadata honours only applicable deadlines from the same origin',
    () async {
      var calls = 0;
      final reader = MetadataReader(
        MockClient((r) async {
          calls++;
          return switch (calls) {
            1 => http.Response('', 404, headers: {'retry-after': '600'}),
            2 => http.Response('', 503, headers: {'retry-after': 'invalid'}),
            3 => http.Response(
              '',
              429,
              headers: {'retry-after': '999999999999999999999999999'},
            ),
            _ => http.Response('{}', 200),
          };
        }),
      );
      addTearDown(reader.dispose);
      final url = Uri.https('one.example', '/version.json');
      for (var i = 0; i < 3; i++) {
        expect(reader.checkCooldown, Duration.zero);
        await expectLater(
          reader.read(url),
          throwsA(isA<http.ClientException>()),
        );
      }
      expect(reader.checkCooldown.inSeconds, inInclusiveRange(86395, 86400));
      expect(
        await reader.read(Uri.https('two.example', '/version.json')),
        isEmpty,
      );
      await expectLater(reader.read(url), throwsA(isA<http.ClientException>()));
      expect(calls, 4);
    },
  );

  test('metadata has one total deadline and ignores a late response', () async {
    final slow = Completer<http.Response>();
    var requests = 0;
    final url = Uri.https('example.org', '/version.json');
    final client = MockClient((r) async {
      if (++requests == 1) return slow.future;
      if (requests == 2) return http.Response('[]', 200);
      return http.Response('{}', 200);
    });
    final reader = MetadataReader(
      client,
      timeout: const Duration(milliseconds: 100),
    );
    final pending = reader.read(url);
    await expectLater(pending, throwsA(isA<TimeoutException>()));
    slow.complete(http.Response('', 503, headers: {'retry-after': '600'}));
    await expectLater(reader.read(url), throwsFormatException);
    expect(await reader.read(url), isEmpty);
    reader.dispose();
    await expectLater(reader.read(url), throwsStateError);
    expect((await client.get(url)).statusCode, 200);
  });

  test('approval refers to the exact checked offer', () async {
    final driver = _Driver();
    final session = PlatformUpdates.withDriver(driver);
    addTearDown(session.dispose);
    final original = (await session.check())!;
    final fresh = (await session.check())!;
    await expectLater(session.apply(expected: original), throwsStateError);
    expect(driver.starts, 0);
    expect(await session.apply(expected: fresh), isTrue);
  });

  for (final withdrawn in [true, false]) {
    testWidgets('deadline refresh after deferral, withdrawn=$withdrawn', (
      tester,
    ) async {
      final driver = _DeadlineDriver(withdrawn);
      final session = PlatformUpdates.withDriver(driver);
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UpdatePrompt(
              updates: session,
              checkInterval: withdrawn ? const Duration(hours: 6) : null,
              child: const Text('Host'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      expect(find.text('Update'), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      expect(driver.checks, 1);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(driver.checks, 2);
      expect(find.text('Later'), findsNothing);
      expect(find.text('Update'), withdrawn ? findsNothing : findsOneWidget);
      expect(driver.starts, 0);
      await tester.pump(const Duration(minutes: 1));
      expect(driver.checks, 2);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'a required prompt waits for permission to retry without automatic consent',
    (tester) async {
      final driver = _ThrottledDriver();
      final session = PlatformUpdates.withDriver(driver);
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UpdatePrompt(
              labels: UpdatePromptLabels.ptBR,
              updates: session,
              child: const Text('Host'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Atualizar'));
      await tester.pumpAndSettle();
      expect(find.text('Tente novamente mais tarde'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      expect(find.text('Mais tarde'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      driver.checkCooldown = const Duration(seconds: 10);
      await tester.pump(const Duration(seconds: 30));
      expect(find.text('Tente novamente mais tarde'), findsOneWidget);
      driver.checkCooldown = Duration.zero;
      await tester.pump(const Duration(seconds: 10));
      expect(driver.checks, 1);
      expect(find.text('Verificar novamente'), findsOneWidget);
      await tester.tap(find.text('Verificar novamente'));
      await tester.pumpAndSettle();
      expect(driver.checks, 2);
      expect(driver.starts, 1);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets('prompt respects an extended cooldown until polling can resume', (
    tester,
  ) async {
    final driver = _LimitedDriver()
      ..checkCooldown = const Duration(seconds: 35);
    final session = PlatformUpdates.withDriver(driver);
    addTearDown(session.dispose);
    expect(
      () => session.nextCheckDelay(const Duration(seconds: -1)),
      throwsArgumentError,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdatePrompt(
            updates: session,
            checkInterval: const Duration(seconds: 10),
            child: const Text('Host'),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(driver.checks, 1);
    await tester.pump(const Duration(seconds: 34));
    expect(driver.checks, 1);
    driver.checkCooldown = const Duration(seconds: 20);
    await tester.pump(const Duration(seconds: 1));
    expect(driver.checks, 1);
    driver.checkCooldown = Duration.zero;
    await tester.pump(const Duration(seconds: 19));
    expect(driver.checks, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(driver.checks, 2);
    await tester.pump(const Duration(seconds: 10));
    expect(driver.checks, 3);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an extended cooldown only delays an already due poll', (
    tester,
  ) async {
    final driver = _LimitedDriver();
    final session = PlatformUpdates.withDriver(driver);
    addTearDown(session.dispose);
    const interval = Duration(hours: 6);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdatePrompt(
            updates: session,
            checkInterval: interval,
            child: const Text('Host'),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(driver.checks, 1);
    driver.checkCooldown = const Duration(seconds: 5);
    await tester.pump(interval);
    expect(driver.checks, 1);
    driver.checkCooldown = const Duration(seconds: 2);
    await tester.pump(const Duration(seconds: 5));
    expect(driver.checks, 1);
    driver.checkCooldown = Duration.zero;
    await tester.pump(const Duration(seconds: 2));
    expect(driver.checks, 2);
    await tester.pump(interval - const Duration(seconds: 1));
    expect(driver.checks, 2);
    await tester.pump(const Duration(seconds: 1));
    expect(driver.checks, 3);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'checks only in foreground and reschedules when interval changes',
    (tester) async {
      final driver = _Driver();
      final session = PlatformUpdates.withDriver(driver);
      addTearDown(session.dispose);
      Widget prompt(int? seconds) => MaterialApp(
        home: Scaffold(
          body: UpdatePrompt(
            updates: session,
            checkInterval: seconds == null ? null : Duration(seconds: seconds),
            child: const Text('Host'),
          ),
        ),
      );
      await tester.pumpWidget(prompt(10));
      await tester.pump();
      expect(driver.checks, 1);
      await tester.tap(find.text('Later'));
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(driver.checks, 2);
      expect(find.text('Update 2'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(minutes: 5));
      expect(driver.checks, 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(driver.checks, 3);
      await tester.pumpWidget(prompt(20));
      await tester.pump(const Duration(seconds: 12));
      expect(driver.checks, 3);
      await tester.pump(const Duration(seconds: 8));
      expect(driver.checks, 4);
      await tester.pumpWidget(prompt(null));
      await tester.pump(const Duration(minutes: 5));
      expect(driver.checks, 4);
      await tester.pumpWidget(prompt(10));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 5));
      expect(driver.checks, 4);
    },
  );

  testWidgets(
    'finishing a save after suspension waits for a new foreground tap',
    (tester) async {
      final driver = _Driver();
      final session = PlatformUpdates.withDriver(driver);
      addTearDown(session.dispose);
      final saved = Completer<bool>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UpdatePrompt(
              updates: session,
              beforeApply: () => saved.future,
              child: const Text('Host'),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Update'));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      saved.complete(true);
      await tester.pump();
      expect(driver.starts, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(driver.checks, 2);
      expect(driver.starts, 0);
      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      expect(driver.starts, 1);
    },
  );

  for (final mandatory in [false, true]) {
    for (final escape in [false, true]) {
      testWidgets(
        'prompt handles navigation locally (required=$mandatory, escape=$escape)',
        (tester) async {
          final driver = _Driver(mandatory: mandatory);
          final session = PlatformUpdates.withDriver(driver);
          addTearDown(session.dispose);
          final nav = GlobalKey<NavigatorState>();
          await tester.pumpWidget(
            MaterialApp(navigatorKey: nav, home: const Text('Before')),
          );
          unawaited(
            nav.currentState!.push<void>(
              MaterialPageRoute(
                builder: (_) => Scaffold(
                  body: UpdatePrompt(
                    updates: session,
                    labels: UpdatePromptLabels.ptBR,
                    child: const Text('Editor'),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Atualização 2'), findsOneWidget);
          if (escape) {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          } else {
            await tester.binding.handlePopRoute();
          }
          await tester.pumpAndSettle();
          expect(find.text('Editor'), findsOneWidget);
          expect(
            find.text('Atualização 2'),
            mandatory ? findsOneWidget : findsNothing,
          );
          expect(driver.starts, 0);
          if (!mandatory) {
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
            expect(find.text('Before'), findsOneWidget);
          }
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }

  testWidgets('deferral is specific to the displayed build', (tester) async {
    final driver = _Driver()..build = '204';
    final session = PlatformUpdates.withDriver(driver);
    addTearDown(session.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdatePrompt(
            updates: session,
            checkInterval: const Duration(seconds: 5),
            child: const Text('Host'),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Update 2 (204)'), findsOneWidget);
    await tester.tap(find.text('Later'));
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.text('Update 2 (204)'), findsNothing);
    driver.build = '205';
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.text('Update 2 (205)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a slow save cannot be superseded by a timer', (tester) async {
    final driver = _Driver();
    final session = PlatformUpdates.withDriver(driver);
    addTearDown(session.dispose);
    final saved = Completer<bool>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdatePrompt(
            updates: session,
            checkInterval: const Duration(seconds: 5),
            beforeApply: () => saved.future,
            child: const Text('Host'),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Update'));
    await tester.pump(const Duration(minutes: 2));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('Update 2'), findsOneWidget);
    expect(driver.checks, 1);
    saved.complete(true);
    await tester.pump();
    expect(driver.starts, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'a mandatory provider download can stop without bypassing the prompt',
    (tester) async {
      final driver = _Controlled()..phase = 'idle';
      final session = PlatformUpdates.withDriver(driver);
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UpdateKitProvider(
              version: '1',
              updates: session,
              labels: UpdatePromptLabels.ptBR,
              child: const Text('Workspace'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Atualizar'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Cancelar download'), findsOneWidget);
      driver.emit('downloading', 4, 8);
      await tester.pump();
      await tester.pump();
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        0.5,
      );
      await tester.tap(find.text('Cancelar download'));
      await tester.pumpAndSettle();
      expect(find.text('Cancelar download'), findsNothing);
      expect(find.text('Mais tarde'), findsNothing);
      expect(find.text('Atualizar'), findsOneWidget);
      expect(driver.starts, 1);
    },
  );

  testWidgets(
    'pausing a mandatory transfer keeps consent and restart separate',
    (tester) async {
      final driver = _Pausable()..phase = 'idle';
      final session = PlatformUpdates.withDriver(driver);
      addTearDown(session.dispose);
      var approvals = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UpdatePrompt(
              updates: session,
              labels: UpdatePromptLabels.ptBR,
              beforeApply: () async {
                approvals++;
                return true;
              },
              child: const Text('Workspace'),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(session.pauseDownload(), isFalse);
      await tester.tap(find.text('Atualizar'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Pausar download'), findsOneWidget);
      await tester.tap(find.text('Pausar download'));
      await tester.pumpAndSettle();
      expect(find.text('Retomar download'), findsOneWidget);
      expect(find.text('Mais tarde'), findsNothing);
      expect(session.canResumeDownload, isTrue);
      expect(approvals, 1);
      await tester.tap(find.text('Retomar download'));
      await tester.pumpAndSettle();
      expect(approvals, 2);
      expect(driver.starts, 2);
      expect(find.text('Retomar download'), findsNothing);
    },
  );

  testWidgets('a concurrent refresh during save requires a new tap', (
    tester,
  ) async {
    final driver = _Driver();
    final session = PlatformUpdates.withDriver(driver);
    addTearDown(session.dispose);
    var refresh = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdatePrompt(
            updates: session,
            beforeApply: () async {
              if (refresh) await session.check();
              return true;
            },
            child: const Text('Workspace'),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(driver.starts, 0);
    refresh = false;
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(driver.starts, 1);
  });

  test(
    'iOS rechecks system compatibility before presenting a product',
    () async {
      var minimum = '17.9';
      final session = PlatformUpdates.withDriver(
        StoreDriver(
          false,
          'BR',
          httpClient: MockClient(
            (_) async => http.Response(
              jsonEncode({
                'results': [
                  {
                    'kind': 'software',
                    'bundleId': 'com.example.app',
                    'version': '2.0',
                    'trackId': 456,
                    'minimumOsVersion': minimum,
                  },
                ],
              }),
              200,
            ),
          ),
        ),
      );
      addTearDown(session.dispose);
      expect((await session.check())?.version, '2.0');
      minimum = '17.10.1';
      final offer = (await session.check())!;
      minimum = '17.10.2';
      await expectLater(session.apply(expected: offer), throwsStateError);
      expect(await session.check(), isNull);
      minimum = '18';
      expect(await session.check(), isNull);
      expect(calls.where((event) => event.method == 'open'), isEmpty);
      minimum = '17.10';
      final supported = (await session.check())!;
      expect(await session.apply(expected: supported), isTrue);
      expect(calls.where((event) => event.method == 'open'), hasLength(1));
    },
  );

  test('iOS rejects malformed listings without retaining product approval or raw data', () async {
    const valid = {
      'kind': 'software',
      'bundleId': 'com.example.app',
      'version': '2.0',
      'trackId': 456,
      'releaseNotes': 'Fixes',
    };
    final normal = jsonEncode({
      'results': [valid],
    });
    var body = normal;
    final session = PlatformUpdates.withDriver(
      StoreDriver(
        false,
        'BR',
        httpClient: MockClient((_) async => http.Response(body, 200)),
      ),
    );
    addTearDown(session.dispose);
    const marker = 'private-text';
    for (final invalid in [
      '{"results": "$marker"',
      jsonEncode({'results': marker}),
      jsonEncode({
        'results': [valid, valid],
      }),
      jsonEncode({
        'results': [valid, 7],
      }),
      for (final replacement in [
        {
          'version': [marker],
        },
        {'version': '9' * 200},
        {'version': '2.0.1.5'},
        {'minimumOsVersion': marker},
        {'minimumOsVersion': 17},
        {'trackId': marker},
        {'trackId': -1},
        {'trackId': null, 'version': '1.9'},
        {
          'releaseNotes': [marker],
        },
      ])
        jsonEncode({
          'results': [
            {...valid, ...replacement},
          ],
        }),
    ]) {
      body = normal;
      await session.check();
      body = invalid;
      await expectLater(
        session.check(),
        throwsA(
          isA<FormatException>().having(
            (error) => error.toString(),
            'description',
            isNot(contains(marker)),
          ),
        ),
      );
      expect(session.available, isNull);
      await expectLater(session.apply(), throwsStateError);
    }
    expect(calls.where((event) => event.method == 'open'), isEmpty);
  });

  test('changed App Store release notes require a new decision', () async {
    var notes = 'First';
    final session = PlatformUpdates.withDriver(
      StoreDriver(
        false,
        'BR',
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'results': [
                {
                  'kind': 'software',
                  'bundleId': 'com.example.app',
                  'version': '2.0',
                  'trackId': 456,
                  'releaseNotes': notes,
                },
              ],
            }),
            200,
          ),
        ),
      ),
    );
    addTearDown(session.dispose);
    final old = await session.check();
    notes = 'Updated description';
    await expectLater(session.apply(expected: old), throwsStateError);
    expect(calls.where((event) => event.method == 'open'), isEmpty);
    final fresh = await session.check();
    expect(fresh!.notes, notes);
    expect(await session.apply(expected: fresh), isTrue);
  });

  test('store errors never look like a valid no-update response', () async {
    for (final response in [
      http.Response('busy', 503),
      http.Response('x' * 1048577, 200),
    ]) {
      final driver = StoreDriver(
        false,
        'US',
        httpClient: MockClient((_) async => response),
      );
      await expectLater(driver.check(), throwsA(isA<http.ClientException>()));
      driver.dispose();
    }
  });
  test('flags require known keys and boolean values', () async {
    OverlayAssets decode(String json) => OverlayAssets.decode(
      utf8.encode(jsonEncode({'flags.json': base64Encode(utf8.encode(json))})),
      allowed: {'flags.json'},
    );
    expect(await decode('{"draft":true}').flags('flags.json', {'draft'}), {
      'draft': true,
    });
    for (final data in ['{"unknown":false}', '{"draft":42}']) {
      await expectLater(
        decode(data).flags('flags.json', {'draft'}),
        throwsFormatException,
      );
    }
  });
  testWidgets('a progress stream error allows a fresh check without handoff', (
    tester,
  ) async {
    final driver = _ProgressDriver();
    final session = PlatformUpdates.withDriver(driver);
    addTearDown(session.dispose);
    final errors = <Object>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdatePrompt(
            updates: session,
            onError: errors.add,
            child: const Text('Host'),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    final error = StateError('Private adapter details');
    driver.events.addError(error);
    await tester.pump();
    await tester.pump();
    expect(errors, [same(error)]);
    expect(session.status.error, same(error));
    expect(find.textContaining('Private'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Later'), findsNothing);
    expect(find.text('Check again'), findsOneWidget);
    driver.phase = 'ready';
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(find.text('Restart'), findsOneWidget);
    expect(session.status.error, isNull);
    expect(driver.starts, 0);
  });

  testWidgets('progress errors during a save invalidate the pending tap', (
    tester,
  ) async {
    final driver = _ProgressDriver()..phase = 'ready';
    final session = PlatformUpdates.withDriver(driver);
    addTearDown(session.dispose);
    final save = Completer<bool>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdatePrompt(
            updates: session,
            beforeApply: () => save.future,
            child: const Text('Host'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restart'));
    await tester.pump();
    driver.events.addError(StateError('Progress unavailable'));
    await tester.pump();
    save.complete(true);
    await tester.pumpAndSettle();
    expect(driver.starts, 0);
    expect(find.text('Check again'), findsOneWidget);
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(find.text('Restart'), findsOneWidget);
    expect(driver.starts, 0);
  });

  testWidgets(
    'Portuguese mandatory Play progress recovers after offline resume',
    (tester) async {
      final driver = _ProgressDriver();
      final session = PlatformUpdates.withDriver(driver);
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UpdatePrompt(
              updates: session,
              labels: UpdatePromptLabels.ptBR,
              child: const Text('Workspace'),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Atualização 5'), findsOneWidget);
      expect(find.text('Mais tarde'), findsNothing);
      final progress = find.byType(LinearProgressIndicator);
      expect(tester.widget<LinearProgressIndicator>(progress).value, isNull);
      expect(find.textContaining('%'), findsNothing);
      driver.emit('downloading', 2, 5);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<LinearProgressIndicator>(progress).value, 0.4);
      expect(find.text('40%'), findsOneWidget);
      expect(
        tester.widget<LinearProgressIndicator>(progress).semanticsValue,
        '40%',
      );
      driver.emit('downloading', 999, 1000);
      await tester.pump();
      await tester.pump();
      expect(find.text('99%'), findsOneWidget);
      driver.emit('downloading', 9, 5);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<LinearProgressIndicator>(progress).value, 1);
      driver.offline = true;
      driver.emit('failed', 0, 0);
      await tester.pump();
      await tester.pump();
      expect(find.text('Verificar novamente'), findsOneWidget);
      expect(progress, findsNothing);
      driver.offline = false;
      driver.phase = 'ready';
      await tester.tap(find.text('Verificar novamente'));
      await tester.pumpAndSettle();
      expect(find.text('Reiniciar'), findsOneWidget);
      expect(driver.starts, 0);
    },
  );
  for (final mandatory in [false, true]) {
    testWidgets(
      'update gate preserves the mounted host, mandatory=$mandatory',
      (tester) async {
        final driver = _Driver(mandatory: mandatory);
        final session = PlatformUpdates.withDriver(driver);
        addTearDown(session.dispose);
        var save = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UpdatePrompt(
                updates: session,
                beforeApply: () async => save,
                child: const Text('Original'),
              ),
            ),
          ),
        );
        final element = tester.element(find.text('Original'));
        await tester.pump();
        expect(find.text('Update 2'), findsOneWidget);
        expect(find.semantics.byLabel('Original'), findsNothing);
        expect(find.text('Later'), mandatory ? findsNothing : findsOneWidget);
        await tester.tap(find.text('Update'));
        await tester.pump();
        expect(driver.starts, 0);
        save = true;
        await tester.tap(find.text('Update'));
        await tester.pumpAndSettle();
        expect(driver.starts, 1);
        expect(tester.element(find.text('Original')), same(element));
        expect(find.semantics.byLabel('Original'), findsOneWidget);
        expect(find.text('Update 2'), findsNothing);
      },
    );
  }
}

class _PendingSetup extends _Driver {
  final pending = Completer<PlatformOffer?>();
  int disposed = 0;
  @override
  Future<PlatformOffer?> check() {
    checks++;
    return pending.future;
  }

  @override
  void dispose() => disposed++;
}
