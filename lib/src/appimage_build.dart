// Publisher-only Linux packaging. The host supplies trusted local tools.
// No code is downloaded or executed from the Flutter release bundle.
import 'dart:io';

import 'package:path/path.dart' as p;

import 'desktop_config.dart';
import 'project_bundle.dart';

Future<void> _regular(File file) async {
  if (await FileSystemEntity.type(file.path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw const FormatException('Expected a regular packaging input');
  }
}

/// Inspect the publisher-supplied icon before invoking any tools.
Future<void> checkAppImageIcon(File icon) async {
  await _regular(icon);
  final png = await icon
      .openRead(0, 24)
      .fold<List<int>>([], (a, b) => a..addAll(b));
  if (png.length != 24 ||
      png.take(8).join(',') != '137,80,78,71,13,10,26,10' ||
      png.sublist(12, 16).join(',') != '73,72,68,82' ||
      png.sublist(16, 20).join(',') != png.sublist(20, 24).join(',') ||
      png.sublist(16, 20).every((b) => b == 0) ||
      await icon.length() > 8 * 1024 * 1024) {
    throw const FormatException('Supply a square PNG icon up to 8 MiB');
  }
}

/// Materialize an AppDir with the Flutter layout preserved beside its runner.
/// Use an empty private parent outside the source bundle.
Future<Directory> prepareAppDir({
  required DesktopConfig config,
  required Directory bundle,
  required String runner,
  required File icon,
  required Directory parent,
}) async {
  if (!config.target.startsWith('linux-') ||
      !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,120}$').hasMatch(runner)) {
    throw const FormatException(
      'Expected a Linux desktop project and a simple runner basename',
    );
  }
  await checkAppImageIcon(icon);
  final app = await parent.createTemp('flutter.AppDir-');
  final bin = await Directory(p.join(app.path, 'usr', 'bin'))
      .create(recursive: true);
  await stageDesktopBundle(config, bundle, runner, bin);
  await _regular(File(p.join(bin.path, 'lib', 'libapp.so')));
  if ((await File(p.join(bin.path, runner)).stat()).mode & 0x49 == 0) {
    throw const FormatException('The Flutter runner must be executable');
  }
  await Link(p.join(app.path, 'AppRun')).create('usr/bin/$runner');
  await icon.copy(p.join(app.path, '$runner.png'));
  await Link(p.join(app.path, '.DirIcon')).create('$runner.png');
  await File(p.join(app.path, '$runner.desktop')).writeAsString(
    '[Desktop Entry]\nType=Application\nName=${config.app}\nExec=$runner\nIcon=$runner\nCategories=Utility;\nTerminal=false\n',
    flush: true,
  );
  return app;
}

/// Generate a type 2 AppImage with a local runtime. The builder receives
/// no signing seed, inherited environment or application shutdown hooks.
Future<File> buildAppImage({
  required DesktopConfig config,
  required Directory bundle,
  required String runner,
  required File icon,
  required File tool,
  required File runtime,
  required Directory output,
}) async {
  if (!Platform.isLinux) throw UnsupportedError('Build AppImages on Linux');
  if (!tool.isAbsolute || !runtime.isAbsolute) {
    throw const FormatException(
      'Use absolute paths for appimagetool and its runtime',
    );
  }
  await _regular(tool);
  await _regular(runtime);
  if (await desktopImageTarget(runtime) != config.target) {
    throw const FormatException(
      'Runtime architecture differs from the project',
    );
  }
  final work = await output.createTemp('.packaging-');
  try {
    final app = await prepareAppDir(
      config: config,
      bundle: bundle,
      runner: runner,
      icon: icon,
      parent: work,
    );
    final image = File(p.join(output.path, '$runner.AppImage')).absolute;
    await runPackager(
      tool.path,
      ['--runtime-file', runtime.path, app.absolute.path, image.path],
      work,
      {
        'PATH': '/usr/bin:/bin',
        'HOME': work.absolute.path,
        'APPIMAGE_EXTRACT_AND_RUN': '1',
        'ARCH': config.target == 'linux-arm64' ? 'aarch64' : 'x86_64',
        'VERSION': config.version,
      },
    );
    await _regular(image);
    final magic = await image
        .openRead(8, 11)
        .fold<List<int>>([], (a, b) => a..addAll(b));
    if (magic.join(',') != '65,73,2' ||
        await desktopImageTarget(image) != config.target ||
        await image.length() <= await runtime.length() ||
        (await image.stat()).mode & 0x49 == 0) {
      throw const FormatException(
        'Expected an executable type 2 AppImage matching this target',
      );
    }
    return image;
  } finally {
    await work.delete(recursive: true);
  }
}
