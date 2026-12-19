// Harmless native fixture built for CI. Only signal that the OS launched it.
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  final profile = Platform.environment['KIT_TEST_DIR']!;
  final signal = Platform.environment.containsKey('KIT_TEST_EXIT')
      ? jsonEncode(args)
      : 'ok';
  File('$profile/started.tmp').writeAsStringSync(signal, flush: true);
  File('$profile/started.tmp').renameSync('$profile/started');
}
