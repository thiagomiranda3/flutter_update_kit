// Verify the host navigator and user input survive screen updates.
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/desktop.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/widgets.dart';

void main() {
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
