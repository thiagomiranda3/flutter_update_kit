// Harmless native fixture built for CI. Only signal that the OS launched it.
import 'dart:io';

void main() {
  final profile = Platform.environment['KIT_TEST_DIR']!;
  File('$profile/started').writeAsStringSync('ok', flush: true);
}
