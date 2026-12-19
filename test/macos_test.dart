// Plugin contract tests. The Getman native pilot covers the Sparkle process.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/macos.dart';
import 'package:flutter_update_kit/src/sparkle_driver.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter_update_kit/macos');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  String? readyId;
  String? readyBuild;
  var releaseChannel = 'beta';
  setUp(() {
    readyId = null;
    readyBuild = '204';
    releaseChannel = 'beta';
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'aotStatus') {
        return {
          'highest': 9,
          'running': 8,
          'pending': 9,
          'confirmed': 8,
          'previous': 6,
        };
      }
      if (call.method == 'status') {
        return {
          'channel': releaseChannel,
          'busy': true,
          'canCheck': false,
          'automaticChecks': false,
          'automaticDownloads': true,
          'allowsAutomaticUpdates': true,
          'readyBuild': ?readyBuild,
          'readyId': ?readyId,
        };
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('withdraw only an explicitly selected positive sequence', () async {
    final status = await MacAotUpdates.status();
    expect(status, (
      highest: 9,
      running: 8,
      pending: 9,
      trial: null,
      confirmed: 8,
      previous: 6,
    ));
    await expectLater(MacAotUpdates.rollback(0), throwsArgumentError);
    await MacAotUpdates.rollback(status.pending!);
    expect(calls.map((call) => call.method), ['aotStatus', 'aotRollback']);
    expect(calls.last.arguments, 9);
  });

  test('code push is independent of Sparkle setup', () async {
    final data = Uint8List(249)..last = 7;
    await MacAotUpdates.stage(data);
    await MacAotUpdates.confirm();
    expect(calls.map((call) => call.method), ['aotStage', 'aotConfirm']);
    expect(calls.first.arguments, data);
  });

  test(
    'Sparkle never receives install on stale build or failed flush',
    () async {
      await expectLater(
        MacUpdates.quitAndInstall(
          build: '203',
          flush: () async => fail('Stale'),
        ),
        throwsStateError,
      );
      await expectLater(
        MacUpdates.quitAndInstall(
          build: '204',
          flush: () async => throw StateError('Unsaved'),
        ),
        throwsStateError,
      );
      expect(calls.where((call) => call.method == 'install'), isEmpty);
      await MacUpdates.quitAndInstall(
        build: '204',
        flush: () async {
          expect(calls.last.method, 'status');
          await expectLater(
            MacUpdates.quitAndInstall(
              build: '204',
              flush: () async => fail('Duplicate'),
            ),
            throwsStateError,
          );
        },
      );
      expect(calls.last.method, 'install');
      expect(calls.last.arguments, {'build': '204', 'channel': 'beta'});
      expect(calls.where((call) => call.method == 'install'), hasLength(1));
    },
  );

  test(
    'managed install pins the exact consent through asynchronous saves',
    () async {
      readyId = 'a';
      await expectLater(
        MacUpdates.quitAndInstall(
          build: '204',
          readyId: 'stale',
          flush: () async => fail('Superseded before consent'),
        ),
        throwsStateError,
      );
      for (final change in <void Function()>[
        () => readyId = 'b',
        () => releaseChannel = 'stable',
        () => readyBuild = null,
      ]) {
        await expectLater(
          MacUpdates.quitAndInstall(
            build: '204',
            flush: () async {
              change();
            },
          ),
          throwsStateError,
        );
      }
      expect(calls.where((call) => call.method == 'install'), isEmpty);
      readyBuild = '204';
      await MacUpdates.quitAndInstall(
        build: '204',
        readyId: 'b',
        flush: () async {},
      );
      expect(calls.last.method, 'install');
      expect(calls.last.arguments, {
        'build': '204',
        'channel': 'stable',
        'readyId': 'b',
      });
    },
  );

  test(
    'Sparkle metadata distinguishes builds and does not install on probe',
    () async {
      final driver = SparkleDriver();
      addTearDown(driver.dispose);
      String build = '204';
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'probe') {
          await messenger.handlePlatformMessage(
            channel.name,
            channel.codec.encodeMethodCall(
              MethodCall('event', {
                'phase': 'available',
                'build': build,
                'version': '2.0',
                'critical': 'true',
                'notes': 'Restart to apply.',
              }),
            ),
            (_) {},
          );
        }
        return null;
      });
      final first = (await driver.check())!;
      expect(first.version, '2.0');
      expect(first.build, '204');
      expect(first.critical, isTrue);
      expect(first.mandatory, isFalse);
      expect(first.notes, 'Restart to apply.');
      build = '205';
      final second = (await driver.check())!;
      await expectLater(
        driver.apply(first, immediate: false),
        throwsStateError,
      );
      expect(calls.where((c) => c.method == 'check'), isEmpty);
      expect(await driver.apply(second, immediate: false), isTrue);
      expect(calls.where((c) => c.method == 'check'), hasLength(1));
      expect(calls.where((c) => c.method == 'install'), isEmpty);
    },
  );

  for (final phase in ['available', 'current', 'aborted']) {
    test(
      'native Sparkle cycle takes precedence over an unrelated event ($phase)',
      () async {
        final driver = SparkleDriver();
        addTearDown(driver.dispose);
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'probe') return null;
          expect(call.arguments, {'awaitResult': true});
          await messenger.handlePlatformMessage(
            channel.name,
            channel.codec.encodeMethodCall(
              const MethodCall('event', {
                'phase': 'available',
                'build': '200',
                'version': '1.9',
              }),
            ),
            (_) {},
          );
          return {'phase': phase, 'build': '205', 'version': '2.0'};
        });
        if (phase == 'aborted') {
          await expectLater(driver.check(), throwsStateError);
        } else {
          final offer = await driver.check();
          expect(offer?.build, phase == 'current' ? isNull : '205');
        }
      },
    );
  }

  test('disposing during a pending Sparkle probe drops its listener', () async {
    final driver = SparkleDriver();
    final started = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'probe') started.complete();
      return null;
    });
    final pending = driver.check();
    await started.future;
    driver.dispose();
    driver.dispose();
    await expectLater(
      pending.timeout(const Duration(seconds: 1)),
      throwsStateError,
    );
    await expectLater(driver.check(), throwsStateError);
  });

  test('probe and status leave automatic preferences unchanged', () async {
    await MacUpdates.start(channel: 'beta', manageRelaunch: true);
    await MacUpdates.probe();
    final state = await MacUpdates.status();
    expect(state.channel, 'beta');
    expect(state.automaticDownloads, isTrue);
    expect(state.automaticChecks, isFalse);
    expect(calls.first.arguments, {'channel': 'beta', 'manageRelaunch': true});
    expect(calls.where((c) => c.method == 'configure'), isEmpty);
    await MacUpdates.configure(downloads: false);
    expect(calls.last.arguments, {'downloads': false});
  });
}
