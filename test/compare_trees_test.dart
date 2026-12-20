// Read-only measurement must verify changed bytes and preserve both inputs.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../tool/compare_trees.dart' show compareTrees;

void main() {
  test(
    'measure changes, new and removed files, mode only and empty files',
    () async {
      final root = await Directory.systemTemp.createTemp('kit-compare-');
      addTearDown(() => root.delete(recursive: true));
      final before = await root.createTemp('before');
      final after = await root.createTemp('after');
      Future<File> put(Directory parent, String name, String data) =>
          File(p.join(parent.path, name)).writeAsString(data);
      await put(before, 'removed', 'old');
      await put(after, 'added', 'new');
      await put(after, 'empty', '');
      for (final dir in [before, after]) {
        await put(dir, 'stable', 'unchanged');
        await put(dir, 'run', 'same');
        await put(dir, 'native', '${dir == before ? "a" : "b"}${"x" * 8192}');
      }
      if (!Platform.isWindows) {
        for (final dir in [before, after]) {
          final mode = dir == before ? '600' : '700';
          expect(
            (await Process.run('/bin/chmod', [
              mode,
              p.join(dir.path, 'run'),
            ])).exitCode,
            0,
          );
        }
      }
      final report = await compareTrees(before, after);
      expect(report['added'], 2);
      expect(report['removed'], 1);
      expect(report['changedFiles'], 1);
      expect(report['modeChanges'], Platform.isWindows ? 0 : 1);
      expect(report['unchangedBytes'], 13);
      expect(report['reconstructedFiles'], 3);
      expect(await File(p.join(before.path, 'removed')).readAsString(), 'old');
      expect(await File(p.join(after.path, 'empty')).length(), 0);
      if (!Platform.isWindows) {
        await Link(p.join(after.path, 'link')).create(before.path);
        await expectLater(compareTrees(before, after), throwsFormatException);
      }
    },
  );
}
