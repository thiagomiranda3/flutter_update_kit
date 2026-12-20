// Only Flutter hosts have an application frame scheduler.
import 'package:flutter/widgets.dart';

/// Schedule one check, including when setup runs on an idle binding.
void afterFirstFrame(void Function() callback) {
  final binding = WidgetsBinding.instance;
  binding.addPostFrameCallback((_) => callback());
  binding.ensureVisualUpdate();
}
