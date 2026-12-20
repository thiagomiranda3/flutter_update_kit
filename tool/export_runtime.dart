// Generate a private, dependency-light Flutter plugin from this checkout.
// Never publish the export over the full package. The CLI stays in this repo.
import 'dart:io';

import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  if (args.length != 1) throw ArgumentError('export_runtime NEW_DIRECTORY');
  final root = Directory.fromUri(Platform.script.resolve('../'));
  final destination = Directory(p.absolute(args.single));
  if (FileSystemEntity.typeSync(destination.path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw StateError('Choose a new directory for the runtime export');
  }
  const excluded = {
    'lib/pack.dart',
    'lib/src/project_config.dart',
    'lib/src/project_doctor.dart',
    'lib/src/project_bundle.dart',
    'lib/src/publication.dart',
    'lib/src/object_publication.dart',
    'lib/src/remote_publication.dart',
    'lib/src/previous_release.dart',
    'lib/src/repository_release.dart',
    'lib/src/appimage_build.dart',
    'lib/src/windows_build.dart',
    'lib/src/windows_packaging.dart',
    'lib/aot_patch.dart',
    'lib/aot_plan.dart',
    'lib/src/macos_build.dart',
    'lib/eval.dart',
    'lib/logic.dart',
    'lib/screens.dart',
    'lib/analysis_options.yaml',
  };
  final spec = File(p.join(root.path, 'pubspec.yaml')).readAsLinesSync();
  final runtime = StringBuffer();
  var omit = false;
  for (final line in spec) {
    if (line.trim().isNotEmpty && !line.startsWith(' ')) {
      omit = [
        'screenshots:',
        'executables:',
        'dev_dependencies:',
      ].contains(line);
    }
    if (!omit &&
        !RegExp(r'^  (analyzer|dart_eval|flutter_eval|yaml):').hasMatch(line)) {
      runtime.writeln(line);
    }
  }
  runtime.writeln('publish_to: none');
  await destination.create(recursive: true);
  await File(p.join(destination.path, 'pubspec.yaml'))
      .writeAsString(runtime.toString());
  await File(p.join(root.path, 'LICENSE'))
      .copy(p.join(destination.path, 'LICENSE'));
  for (final folder in ['lib', 'android', 'ios', 'macos']) {
    await for (final item in Directory(
      p.join(root.path, folder),
    ).list(recursive: true, followLinks: false)) {
      if (item is! File) continue;
      final parts = p.split(p.relative(item.path, from: root.path));
      if (parts.any(
        (v) =>
            v.startsWith('.') ||
            v == 'build' ||
            v == 'local.properties' ||
            v == 'Package.resolved',
      )) {
        continue;
      }
      final name = parts.join('/');
      if (name.startsWith('android/src/test/')) continue;
      if (excluded.contains(name)) continue;
      if (folder != 'lib' &&
          !RegExp(r'\.(swift|podspec|kts|xml|kt)$').hasMatch(name)) {
        continue;
      }
      final file = File(p.joinAll([destination.path, ...parts]));
      await file.parent.create(recursive: true);
      await item.copy(file.path);
    }
  }
}
