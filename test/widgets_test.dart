// Verify the host navigator and user input survive screen updates.
import 'dart:async';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/setup.dart';
import 'package:flutter_update_kit/widgets.dart';
import 'package:http/http.dart' as http;

void main() {
  for (final offline in [false, true]) {
    testWidgets(
      'provider preserves typing during deferred startup, offline=$offline',
      (tester) async {
        final driver = _PendingDriver();
        final updates = PlatformUpdates.withDriver(driver);
        final errors = <Object>[];
        Widget page() => MaterialApp(
          home: Scaffold(
            body: UpdateKitProvider(
              version: '1.0.0',
              updates: updates,
              onError: errors.add,
              child: Builder(
                builder: (context) {
                  expect(UpdateKitProvider.of(context), same(updates));
                  return const TextField();
                },
              ),
            ),
          ),
        );
        await tester.pumpWidget(page());
        expect(driver.checks, 1);
        expect(driver.phase, SchedulerPhase.postFrameCallbacks);
        final editor = tester.element(find.byType(TextField));
        await tester.enterText(find.byType(TextField), 'unsent draft');
        await tester.pumpWidget(page());
        expect(driver.checks, 1);
        if (offline) {
          driver.pending.completeError(const SocketException('offline'));
        } else {
          driver.pending.complete(const PlatformOffer('2.0.0'));
        }
        await tester.pumpAndSettle();
        if (!offline) {
          await tester.tap(find.text('Later'));
          await tester.pumpAndSettle();
        }
        expect(errors, offline ? hasLength(1) : isEmpty);
        expect(tester.element(find.byType(TextField)), same(editor));
        expect(find.text('unsent draft'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        expect(driver.disposals, 1);
      },
    );
  }

  testWidgets('screen swap keeps the route, form text and selection', (
    tester,
  ) async {
    final module = ValueNotifier<Widget?>(null);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        builder: (_, child) => ValueListenableBuilder(
          valueListenable: module,
          builder: (_, screen, _) =>
              UpdateSurface(screen: screen, child: child!),
        ),
        home: const Scaffold(body: Text('home')),
      ),
    );
    navigator.currentState!.push<void>(
      MaterialPageRoute(builder: (_) => const Scaffold(body: TextField())),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'unsaved');
    final element = tester.element(find.byType(TextField));
    final before = tester
        .widget<EditableText>(find.byType(EditableText))
        .controller
        .selection;
    module.value = const Scaffold(body: Text('Updated screen'));
    await tester.pump();
    expect(find.text('Updated screen').hitTestable(), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    module.value = null;
    await tester.pump();
    expect(tester.element(find.byType(TextField)), same(element));
    expect(find.text('unsaved'), findsOneWidget);
    expect(navigator.currentState!.canPop(), isTrue);
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText))
          .controller
          .selection,
      before,
    );
    module.dispose();
  });

  test(
    'session waits for settlement, suspends polling and reports errors once',
    () async {
      const delay = Duration(seconds: 5);
      final kit = _DelayedKit();
      final errors = <Object>[];
      final ticks = <void Function()>[];
      await runZoned(
        () async {
          final session = await FlutterUpdateKit.initialize(
            kit: kit,
            prepareToQuit: () async => true,
            quit: () async {},
            checkInterval: delay,
            immediately: false,
            onError: errors.add,
          );
          addTearDown(session.close);
          expect(session.checksEnabled, isTrue);
          ticks.removeAt(0)();
          await Future<void>.delayed(Duration.zero);
          expect(kit.requests.length, 1);
          expect(ticks, isEmpty);
          kit.requests.single.completeError(StateError('offline'));
          await Future<void>.delayed(Duration.zero);
          expect(errors, [isA<StateError>()]);
          ticks.removeAt(0)();
          await Future<void>.delayed(Duration.zero);
          expect(kit.requests.length, 2);
          session.pauseChecks();
          kit.requests.last.completeError(http.RequestAbortedException(null));
          await Future<void>.delayed(Duration.zero);
          expect(errors.length, 1);
          expect(ticks, isEmpty);
          expect(session.checksEnabled, isFalse);
          session.resumeChecks();
          session.resumeChecks();
          expect(ticks, hasLength(1));
          ticks.removeAt(0)();
          await Future<void>.delayed(Duration.zero);
          expect(kit.requests.length, 3);
          final closing = session.close();
          expect(session.close(), same(closing));
          expect(session.checksEnabled, isFalse);
          expect(kit.shutdowns, 1);
          kit.requests.last.complete(null);
          await closing;
          await Future<void>.delayed(Duration.zero);
          session.resumeChecks();
          expect(session.checksEnabled, isFalse);
          expect(ticks, isEmpty);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            final timer = parent.createTimer(zone, duration, callback);
            if (duration == delay) {
              ticks.add(() {
                expect(timer.isActive, isTrue);
                timer.cancel();
                zone.run(callback);
              });
            }
            return timer;
          },
        ),
      );
    },
  );

  testWidgets('server delay expires without sending a check', (tester) async {
    final kit = _CoolingKit();
    final updater = AutoUpdater(
      kit,
      prepareToQuit: () async => false,
      quit: () async {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: UpdatePanel(updater: updater)),
      ),
    );
    FilledButton button() =>
        tester.widget<FilledButton>(find.byType(FilledButton));
    expect(find.textContaining('private'), findsNothing);
    expect(button().onPressed, isNull);
    kit.wait = const Duration(seconds: 2);
    await tester.pump(const Duration(seconds: 5));
    expect(button().onPressed, isNull);
    kit.wait = Duration.zero;
    await tester.pump(const Duration(seconds: 2));
    expect(button().onPressed, isNotNull);
    expect(kit.requests, isEmpty);
  });

  testWidgets('manual session binds the panel and honours an ordinary exit', (
    tester,
  ) async {
    final kit = UpdateKit(
      app: 'demo',
      target: 'linux-x64',
      current: '1.0.0',
      channel: 'stable',
      abi: 'test',
      feed: Uri.https('example.invalid', '/feed.json'),
      storage: Directory.systemTemp,
      publicKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
    );
    final session = await FlutterUpdateKit.initialize(
      kit: kit,
      prepareToQuit: () async => true,
      quit: () async {},
      immediately: false,
      checkInterval: null,
      autoInstallOnAppQuit: false,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: UpdatePanel(updater: session.updater)),
      ),
    );
    expect(find.text('Check for updates').hitTestable(), findsOneWidget);
    expect(await session.onExitRequested(), isTrue);
    addTearDown(session.close);
  });
}

class _DelayedKit extends Fake implements UpdateKit {
  final requests = <Completer<Update?>>[];

  @override
  Duration nextCheckDelay([Duration minimum = Duration.zero]) => minimum;

  @override
  Future<Update?> check({bool manual = false}) {
    requests.add(Completer<Update?>());
    return requests.last.future;
  }

  @override
  Stream<UpdateEvent> get events => const Stream.empty();

  int shutdowns = 0;

  @override
  Future<void> close() async {
    dispose();
    if (requests.isNotEmpty && !requests.last.isCompleted) {
      await requests.last.future;
    }
  }

  @override
  void dispose() => shutdowns++;
}

class _CoolingKit extends _DelayedKit {
  Duration wait = const Duration(seconds: 5);

  @override
  Duration nextCheckDelay([Duration minimum = Duration.zero]) => wait;

  @override
  UpdateEvent get lastEvent => (
    phase: Phase.failed,
    received: 0,
    total: 0,
    transferred: 0,
    bytesPerSecond: 0,
    update: null,
    version: null,
    error: TimeoutException('private server details'),
  );
}

class _PendingDriver extends PlatformDriver {
  final pending = Completer<PlatformOffer?>();
  int checks = 0, disposals = 0;
  SchedulerPhase? phase;
  @override
  Future<PlatformOffer?> check() {
    checks++;
    phase = SchedulerBinding.instance.schedulerPhase;
    return pending.future;
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async =>
      fail('Unexpected install');
  @override
  void dispose() => disposals++;
}
