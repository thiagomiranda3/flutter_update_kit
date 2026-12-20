// Browser tests run on Chrome using Flutter's real browser runtime.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/setup.dart';
import 'package:flutter_update_kit/src/web_driver.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets(
    'defer a deployment with an unsaved edit, then reload after saving',
    (tester) async {
      final pending = Completer<http.Response>();
      var requests = 0, reloads = 0, saves = 0;
      final driver = BrowserUpdatePlugin(
        '1.0.0',
        Uri.base.resolve('/editor/'),
        () => reloads++,
        MockClient((request) async {
          expectSync(request.url.path, '/editor/version.json');
          if (++requests == 1) return pending.future;
          return http.Response('{"version":"3.0.0"}', 200);
        }),
      );
      TextEditingController editor() =>
          tester.widget<EditableText>(find.byType(EditableText)).controller;
      TextEditingValue? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UpdateKitProvider(
              version: '1.0.0',
              updates: PlatformUpdates.withDriver(driver),
              beforeApply: () async {
                if (++saves == 1) return false;
                saved = editor().value;
                return true;
              },
              child: const TextField(),
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), 'draft in progress');
      final original = editor();
      final draft = original.value;
      pending.complete(http.Response('{"version":"2.0.0"}', 200));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      expect(saves, 1);
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      expect(editor(), same(original));
      expect(editor().value, draft);
      expect(requests, 1);
      expect(reloads, 0);
      expect(saved, isNull);

      await tester.enterText(find.byType(TextField), 'draft complete');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(requests, 2);
      expect(find.text('Update 3.0.0'), findsOneWidget);
      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      expect(saved?.text, 'draft complete');
      expect(requests, 3);
      expect(saves, 2);
      expect(reloads, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('setup starts one browser check after the frame without reload', (
    tester,
  ) async {
    var requests = 0;
    var reloads = 0;
    final driver = BrowserUpdatePlugin(
      '1.0.0',
      Uri.base,
      () => reloads++,
      MockClient((_) async {
        requests++;
        return http.Response('{"version":"2.0.0"}', 200);
      }),
    );
    final seen = <Object?>[];
    final session = FlutterUpdateKit.setup(
      version: '1.0.0',
      updates: PlatformUpdates.withDriver(driver),
      onChecked: seen.add,
      onError: seen.add,
    );
    addTearDown(session.close);
    expect(requests, 0);
    await tester.pump();
    await tester.pump();
    expect(requests, 1);
    expect(seen, [session.available]);
    expect(session.available?.version, '2.0.0');
    expect(session.status.currentVersion, '1.0.0');
    expect(session.status.offeredVersion, '2.0.0');
    expect(session.status.pendingRestart, isNull);
    expect(session.status.bytesPerSecond, isNull);
    expect(session.status.lastSuccess, isNotNull);
    expect(reloads, 0);
  });

  test(
    'a deployment rate limit covers cache-busted URLs and blocks reload',
    () async {
      var requests = 0;
      final driver = BrowserUpdatePlugin(
        '1.0.0',
        Uri.base.resolve('/release/'),
        () => fail('No approval after rate limiting'),
        MockClient((_) async {
          if (++requests == 1) return http.Response('{"version":"2.0.0"}', 200);
          return http.Response('', 429, headers: {'retry-after': '120'});
        }),
      );
      addTearDown(driver.dispose);
      final offer = (await driver.check())!;
      await expectLater(
        driver.apply(offer, immediate: false),
        throwsA(isA<http.ClientException>()),
      );
      await expectLater(driver.check(), throwsA(isA<http.ClientException>()));
      expect(requests, 2);
      expect(driver.checkCooldown.inSeconds, inInclusiveRange(115, 120));
    },
  );

  test(
    'same-origin check compares numeric build numbers and reloads on consent',
    () async {
      var build = '9';
      var reloaded = false;
      final driver = BrowserUpdatePlugin(
        '1.0.0+9',
        Uri.base.resolve('/nested/'),
        () => reloaded = true,
        MockClient((request) async {
          expect(request.url.path, '/nested/version.json');
          expect(request.url.queryParameters.containsKey('check'), isTrue);
          return http.Response(
            jsonEncode({'version': '1.0.0', 'build_number': build}),
            200,
          );
        }),
      );
      addTearDown(driver.dispose);
      expect(await driver.check(), isNull);
      build = '10';
      final offer = await driver.check();
      expect(offer?.version, '1.0.0+10');
      expect(reloaded, isFalse);
      build = '11';
      await expectLater(
        driver.apply(offer!, immediate: false),
        throwsStateError,
      );
      expect(reloaded, isFalse);
      build = '10';
      await driver.apply(offer, immediate: false);
      expect(reloaded, isTrue);
    },
  );
  test('disposing a pending approval cannot reload the page', () async {
    final pending = Completer<http.Response>();
    final started = Completer<void>();
    var requests = 0;
    var reloads = 0;
    http.Response response() => http.Response('{"version":"1.1.0"}', 200);
    final driver = BrowserUpdatePlugin(
      '1.0.0',
      Uri.base,
      () => reloads++,
      MockClient((request) async {
        if (++requests == 1) return response();
        started.complete();
        return pending.future;
      }),
    );
    final updates = PlatformUpdates.withDriver(driver);
    final offer = (await updates.check())!;
    final applied = expectLater(
      updates.apply(expected: offer),
      throwsA(isA<http.RequestAbortedException>()),
    );
    await started.future;
    await updates.close().timeout(const Duration(seconds: 5));
    await applied;
    pending.complete(response());
    await Future<void>.delayed(Duration.zero);
    expect(reloads, 0);
  });
  test('foreign base rejected before any HTTP call', () async {
    final driver = BrowserUpdatePlugin(
      '1.0.0',
      Uri.parse('https://invalid.example/'),
      () {},
      MockClient((request) => fail('Unexpected cross-origin request')),
    );
    addTearDown(driver.dispose);
    await expectLater(driver.check(), throwsStateError);
  });
  test(
    'embedded build numbers and numeric fields agree before reload',
    () async {
      var body = <String, Object?>{'version': '1.2.3+11'};
      var reloads = 0;
      final driver = BrowserUpdatePlugin(
        '1.2.3+10',
        Uri.base,
        () => reloads++,
        MockClient((_) async => http.Response(jsonEncode(body), 200)),
      );
      addTearDown(driver.dispose);
      final offer = (await driver.check())!;
      expect(offer.version, '1.2.3+11');
      body = {'version': '1.2.3+11', 'build_number': 12};
      await expectLater(
        driver.apply(offer, immediate: false),
        throwsFormatException,
      );
      expect(reloads, 0);
      body = {'version': '1.2.3', 'build_number': 11};
      await driver.apply(offer, immediate: false);
      expect(reloads, 1);
      body = {'version': '1.2.3+9'};
      expect(await driver.check(), isNull);
      body = {'version': '1.2.4', 'build_number': ''};
      expect((await driver.check())!.version, '1.2.4');
    },
  );

  test(
    'malformed deployments never turn into a reload or expose the response',
    () async {
      const marker = 'private-value';
      var body = '{"version":"2.0.0"}';
      final driver = BrowserUpdatePlugin(
        '1.0.0',
        Uri.base,
        () => fail('Invalid reload'),
        MockClient((_) async => http.Response(body, 200)),
      );
      addTearDown(driver.dispose);
      final offer = (await driver.check())!;
      for (final invalid in [
        '{"version": "$marker"',
        for (final value in [
          null,
          1,
          marker,
          '$marker.0.1',
          '9007199254740992.0.0',
          '2.0.0-dev.9007199254740992',
          '2.0.0+9007199254740992',
        ])
          jsonEncode({'version': value}),
        for (final value in [
          false,
          marker,
          {},
          -1,
          '-2',
          '1.5',
          '0x0a',
          '9007199254740992',
        ])
          jsonEncode({'version': '2.0.0', 'build_number': value}),
      ]) {
        body = invalid;
        await expectLater(
          driver.apply(offer, immediate: false),
          throwsA(
            isA<FormatException>().having(
              (error) => error.toString(),
              'description',
              isNot(contains(marker)),
            ),
          ),
        );
      }
    },
  );
}
