// Real Flutter editing and store adapters, with only the OS and lookup mocked.
import 'dart:async';
import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/setup.dart';
import 'package:flutter_update_kit/src/store_driver.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('Play resume requires a fresh offer after the session restarts', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final starts = <Map>[];
    messenger.setMockMethodCallHandler(StoreDriver.channel, (call) async {
      if (call.method == 'check') {
        return {
          'phase': starts.isEmpty ? 'idle' : 'downloading',
          'version': '43',
          'immediate': starts.isEmpty,
          'resume': starts.isNotEmpty,
          'priority': 4,
          'bytes': starts.isEmpty ? 0 : 420,
          'total': 1000,
        };
      }
      expectSync(call.method, 'start');
      starts.add(call.arguments as Map);
      return true;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(StoreDriver.channel, null),
    );
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: TextField())),
    );
    final draft = tester
        .widget<EditableText>(find.byType(EditableText))
        .controller;
    const edit = TextEditingValue(
      text: 'PATCH /ação',
      selection: TextSelection(baseOffset: 11, extentOffset: 7),
    );
    draft.value = edit;
    final original = PlatformUpdates.withDriver(StoreDriver(true, 'BR'));
    addTearDown(original.dispose);
    final offer = (await original.check())!;
    expect(await original.apply(expected: offer, immediate: true), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await original.close();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final resumed = PlatformUpdates.withDriver(StoreDriver(true, 'BR'));
    addTearDown(resumed.close);
    final replacement = (await resumed.check())!;
    expect(replacement.resume, isTrue);
    expect(replacement.downloadFraction, 0.42);
    await expectLater(resumed.apply(expected: offer), throwsStateError);
    expect(starts, hasLength(1));
    expect(await resumed.apply(expected: replacement), isTrue);
    expect(starts.map((e) => e['resume']), [false, true]);
    expect(starts.every((e) => e['immediate'] == true), isTrue);
    expect(starts.first['request'], isNot(starts.last['request']));
    expect(draft.value, edit);
  });

  for (final android in [true, false]) {
    testWidgets(
      '${android ? "Play" : "StoreKit"} preserves the editor when the native request is cancelled',
      (tester) async {
        final messenger = tester.binding.defaultBinaryMessenger;
        final pending = Completer<bool>();
        final opened = <int>[], cancelled = <int>[];
        messenger.setMockMethodCallHandler(StoreDriver.channel, (call) async {
          switch (call.method) {
            case 'identity':
              expectSync(android, isFalse);
              return {'bundle': 'org.example.drafts', 'version': '1.0.0'};
            case 'check':
              expectSync(android, isTrue);
              return {
                'phase': 'idle',
                'version': '42',
                'flexible': true,
                'priority': 3,
              };
            case 'cancelOpen':
              cancelled.add(call.arguments['request'] as int);
              pending.complete(false);
              return null;
            default:
              expectSync(call.method, android ? 'start' : 'open');
              expectSync(
                call.arguments[android ? 'version' : 'id'],
                android ? '42' : 314,
              );
              opened.add(call.arguments['request'] as int);
              return opened.length == 1 ? pending.future : true;
          }
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(StoreDriver.channel, null),
        );
        var listings = 0;
        final client = MockClient((request) async {
          expectSync(android, isFalse);
          expectSync(
            request.url.queryParameters['bundleId'],
            'org.example.drafts',
          );
          expectSync(request.url.queryParameters['country'], 'br');
          listings++;
          return http.Response(
            jsonEncode({
              'results': [
                {
                  'kind': 'software',
                  'bundleId': 'org.example.drafts',
                  'version': '2.0.0',
                  'trackId': 314,
                },
              ],
            }),
            200,
          );
        });
        addTearDown(client.close);
        final updates = PlatformUpdates.withDriver(
          StoreDriver(android, 'BR', httpClient: client),
        );
        addTearDown(updates.close);
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: TextField())),
        );
        await tester.enterText(find.byType(TextField), 'Unsent request');
        final editor = tester
            .widget<EditableText>(find.byType(EditableText))
            .controller;
        editor.selection = const TextSelection(baseOffset: 2, extentOffset: 6);
        final draft = editor.value;
        final initial = (await updates.check())!;
        final dispatch = updates.apply(expected: initial);
        await tester.pump();
        expect(opened, hasLength(1));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(await dispatch, isFalse);
        expect(cancelled, [opened.single]);
        expect(editor.value, draft);
        expect(find.text('Unsent request'), findsOneWidget);

        await tester.enterText(
          find.byType(TextField),
          'Edited after cancellation',
        );
        final retry = (await updates.check())!;
        await expectLater(updates.apply(expected: initial), throwsStateError);
        expect(opened, hasLength(1));
        expect(await updates.apply(expected: retry), isTrue);
        expect(opened.toSet(), hasLength(2));
        expect(listings, android ? 0 : 4);
        expect(editor.text, 'Edited after cancellation');
      },
    );
  }
}
