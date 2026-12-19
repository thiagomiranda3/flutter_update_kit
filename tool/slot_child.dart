// Disposable cross-platform native launch target for CI.
import 'dart:async';
import 'dart:io';

import 'package:flutter_update_kit/supervisor.dart';

Future<void> main() async {
  final profile = Platform.environment['UPDATE_PROFILE'];
  final data = profile == null ? null : File('$profile/data');
  if (Platform.environment['GETMAN_TRIAL'] == 'both') exit(22);
  if (Platform.resolvedExecutable.contains('candidate-slot')) {
    if (data != null) await data.writeAsString('migrated', flush: true);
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
