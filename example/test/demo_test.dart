// Exercise the demo's real signed payload without network access.
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/overlay.dart';
import 'package:update_kit_example/offline.dart';

void main() {
  for (final cancel in [true, false]) {
    testWidgets('live theme and title retain a draft, cancelled=$cancel', (
      tester,
    ) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp(),
      ))!;
      final session = (await tester.runAsync(() => createDemo(root)))!;
      final updater = session.updater;
      final kit = updater.kit;
      await tester.runAsync(() async {
        await updater.checkForUpdates();
        await updater.downloadUpdate();
      });
      await tester.pumpWidget(Demo(session: session, root: root));
      await tester.enterText(find.byType(TextField), 'Unsent draft');
      await tester.tap(find.text('Apply update'));
      for (var attempt = 0; attempt < 300; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (kit.lastEvent?.phase == Phase.trial && cancel) kit.cancel();
        if ([Phase.active, Phase.cancelled].contains(kit.lastEvent?.phase)) {
          break;
        }
      }
      await tester.pumpAndSettle();
      expect(kit.lastEvent?.phase, cancel ? Phase.cancelled : Phase.active);
      expect(find.text('Unsent draft'), findsOneWidget);
      expect(
        find.text(cancel ? 'Update Kit' : 'Update applied'),
        findsOneWidget,
      );
      final brightness = Theme.of(tester.element(find.byType(TextField)))
          .brightness;
      expect(brightness, cancel ? Brightness.light : Brightness.dark);
      final status = (await tester.runAsync(kit.recoveryStatus))!;
      expect(status.trial, isNull);
      expect(status.active?.version, cancel ? null : '1.1.0');
      await tester.pumpWidget(const SizedBox());
    });
  }

  test('check, stage, validate and commit the local demo', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final session = await createDemo(root);
    addTearDown(session.close);
    final updater = session.updater;
    await updater.checkForUpdates();
    await updater.downloadUpdate();
    final module = await updater.kit.bootAssets(allowed: {labels, theme});
    expect(
      (await module!.value.translations(labels, {'title'}))['title'],
      'Update applied',
    );
    await updater.kit.confirm();
  });
}
