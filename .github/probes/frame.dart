// Dedicated Flutter entry point for the second AOT image in the CI probe.
import 'dart:io';

import 'package:flutter/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.shrink());
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  exit(42);
}
