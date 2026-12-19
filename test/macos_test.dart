// Plugin contract tests. The Getman native pilot covers the Sparkle process.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/macos.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter_update_kit/macos');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'status') {
        return {
          'channel': 'beta',
          'busy': true,
          'canCheck': false,
          'automaticChecks': false,
          'automaticDownloads': true,
          'allowsAutomaticUpdates': true,
          'readyBuild': '204',
        };
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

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
      expect(calls.last.arguments, {'build': '204'});
      expect(calls.where((call) => call.method == 'install'), hasLength(1));
    },
  );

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
