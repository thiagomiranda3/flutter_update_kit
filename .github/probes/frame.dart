// Dedicated Flutter entry point for the second AOT image in the CI probe.
import 'dart:io';

import 'package:flutter/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.shrink());
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  if (Platform.isLinux) {
    const version = String.fromEnvironment(
      'KIT_PACKAGE_VERSION',
      defaultValue: '2.0.0',
    );
    stdout.writeln('Rendered Flutter package $version');
    await stdout.flush();
  }
  exit(42);
}
