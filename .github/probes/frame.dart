// Flutter release fixture for AOT recovery and desktop package installation.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_update_kit/supervisor.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.shrink());
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  const version = String.fromEnvironment(
    'KIT_PACKAGE_VERSION',
    defaultValue: '2.0.0',
  );
  if (Platform.environment['KIT_FRAME_DIR'] case final String path
      when Platform.isLinux || Platform.isWindows) {
    final name = version == '1.0.0' ? 'first-frame' : 'next-frame';
    final marker = await File('$path/$name.tmp')
        .writeAsString(version, flush: true);
    await marker.rename('$path/$name');
    exit(0);
  }
  final profile = Platform.environment['UPDATE_PROFILE'];
  final action = Platform.environment['KIT_PROFILE_ACTION'];
  if (profile != null && action != null) {
    final data = File('$profile/request');
    final saved = await data.readAsString();
    if (version == '1.0.0') {
      if (action != 'fail' || saved != 'draft') exit(11);
      await File('$profile/recovered').writeAsString(version, flush: true);
    } else if (action == 'migrate') {
      if (saved != 'draft') exit(12);
      await data.writeAsString('draft-v2', flush: true);
    } else {
      if (saved != 'draft-v2') exit(13);
      await data.writeAsString('new-edit', flush: true);
    }
    await reportHealthy();
    exit(version == '2.0.0' && action == 'fail' ? 17 : 0);
  }
  if (Platform.isLinux) {
    stdout.writeln('Rendered Flutter package $version');
    await stdout.flush();
  }
  exit(42);
}
