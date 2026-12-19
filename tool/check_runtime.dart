// Verify the actual dependency graph after resolving a standalone export.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

void main(List<String> args) {
  final root = Directory(args.single);
  File file(String name) => File(p.join(root.path, name));
  final config = jsonDecode(
    file('.dart_tool/package_config.json').readAsStringSync(),
  ) as Map;
  final packages = (config['packages'] as List)
      .cast<Map>()
      .map((entry) => entry['name'] as String)
      .toSet();
  final leaked = packages.intersection({
    'analyzer',
    'dart_eval',
    'flutter_eval',
    'flutter_test',
  });
  if (!packages.containsAll({'flutter_update_kit', 'flutter'}) ||
      leaked.isNotEmpty ||
      !file('pubspec.yaml').readAsLinesSync().contains('publish_to: none')) {
    throw StateError(
      'Expected a private runtime without compiler or test dependencies. Found $leaked',
    );
  }
  for (final path in [
    'android/src/main/kotlin/dev/miranda/updatekit/FlutterUpdateKitPlugin.kt',
    'android/src/main/kotlin/dev/miranda/updatekit/PlayRequests.kt',
    'android/src/main/AndroidManifest.xml',
    'android/build.gradle.kts',
    'ios/flutter_update_kit.podspec',
    'ios/flutter_update_kit/Sources/flutter_update_kit/StorePresentationOrigin.swift',
    for (final source in ['AOTLedger', 'AOTPatch', 'MacAOT'])
      'macos/flutter_update_kit/Sources/flutter_update_kit/$source.swift',
    for (final platform in ['ios', 'macos']) ...[
      '$platform/flutter_update_kit/Package.swift',
      '$platform/flutter_update_kit/Sources/flutter_update_kit/FlutterUpdateKitPlugin.swift',
    ],
    'lib/src/download_cache.dart',
    'lib/src/web_driver.dart',
    'lib/src/native_driver.dart',
  ]) {
    if (!file(path).existsSync()) {
      throw StateError('Missing runtime file $path');
    }
  }
  stdout.writeln(
    'Standalone runtime verified with ${packages.length - 1} dependencies',
  );
}
