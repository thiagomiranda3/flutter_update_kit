// Exercise the demo's real signed payload without network access.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/overlay.dart';
import 'package:update_kit_example/offline.dart';

void main() {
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
