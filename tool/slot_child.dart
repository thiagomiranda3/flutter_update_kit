// Disposable cross-platform native launch target for CI.
import 'dart:async';
import 'dart:io';

import 'package:flutter_update_kit/supervisor.dart';

Future<void> main() async {
  if (Platform.resolvedExecutable.contains('candidate-slot')) {
    if (Platform.environment['GETMAN_TRIAL'] == 'crash') exit(17);
    if (Platform.environment['GETMAN_TRIAL'] == 'hang') {
      await Future<void>.delayed(const Duration(minutes: 1));
    }
  }
  await reportHealthy();
}
