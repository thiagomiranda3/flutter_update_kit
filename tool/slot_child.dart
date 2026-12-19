// Disposable cross-platform native launch target for CI.
import 'dart:async';
import 'dart:io';

import 'package:flutter_update_kit/supervisor.dart';

Future<void> main() async {
  final profile = Platform.environment['UPDATE_PROFILE'];
  final data = profile == null ? null : File('$profile/data');
  final scenario = Platform.environment['GETMAN_TRIAL'];
  if (scenario == 'both') exit(22);
  if (scenario == 'upgradeAgain') {
    if (await data!.readAsString() != 'saved-v2') exit(24);
    await data.writeAsString('migrated-v3', flush: true);
    await reportHealthy();
    return;
  }
  if (scenario == 'failedAfterConfirm') {
    final restored = Platform.resolvedExecutable.contains('candidate-slot');
    if (await data!.readAsString() != (restored ? 'saved-v2' : 'migrated-v3')) {
      exit(25);
    }
    await reportHealthy();
    if (!restored) exit(26);
    return;
  }
  if (Platform.resolvedExecutable.contains('candidate-slot')) {
    if (scenario == 'blockedJournal') {
      final journal = Platform.environment['TEST_JOURNAL']!;
      await Directory('$journal.next').create();
      await reportHealthy();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await File('$journal.finished').writeAsString('done', flush: true);
      return;
    }
    if (scenario == 'noisy' || scenario == 'embedded') {
      final line = 'UPDATE_READY ${Platform.environment['UPDATE_TRIAL']}';
      stdout.add([255, 254]);
      stdout.add(List.filled(1024 * 1024, 65));
      stdout.writeln(line);
      stdout.writeln('${line}x');
      if (scenario == 'embedded') {
        await stdout.flush();
        return;
      }
      stdout.write(line.substring(0, 5));
      await stdout.flush();
      stdout.write('${line.substring(5)}\r\n');
      stdout.add(List.filled(1024 * 1024, 255));
      await stdout.flush();
      return;
    }
    if (data != null) await data.writeAsString('migrated', flush: true);
    if (scenario == 'interruptedMigration') {
      // Let the probe stop the disposable launcher after the child has
      // migrated its private profile but before it reports a healthy frame.
      final marker = Platform.environment['TEST_MIGRATION']!;
      await File(marker).writeAsString(data!.path, flush: true);
      for (var attempt = 0; attempt < 300; attempt++) {
        if (await File('$marker.stop').exists()) {
          await File('$marker.done').writeAsString('stopped', flush: true);
          exit(17);
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      exit(18);
    }
    if (Platform.environment['GETMAN_TRIAL'] == 'crash') exit(17);
    if (Platform.environment['GETMAN_TRIAL'] == 'hang') {
      await Future<void>.delayed(const Duration(minutes: 1));
    }
  }
  if (data != null &&
      !Platform.resolvedExecutable.contains('candidate-slot') &&
      await data.readAsString() != 'original') {
    exit(23);
  }
  await reportHealthy();
  if (Platform.resolvedExecutable.contains('candidate-slot') &&
      Platform.environment['GETMAN_TRIAL'] == 'late') {
    exit(18);
  }
}
