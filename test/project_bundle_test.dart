// Header and asset matching for the offline desktop build check.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/appimage_build.dart';
import 'package:flutter_update_kit/src/windows_installer.dart';
import 'package:flutter_update_kit/src/windows_packaging.dart';
import 'package:flutter_update_kit/src/windows_build.dart';
import 'package:flutter_update_kit/src/project_bundle.dart';
import 'package:flutter_update_kit/src/project_config.dart';
import 'package:path/path.dart' as p;

Uint8List _header(bool windows, bool arm) {
  final data = ByteData(128);
  if (windows) {
    data.setUint16(0, 0x4d5a);
    data.setUint32(60, 64, Endian.little);
    data.setUint32(64, 0x50450000);
    data.setUint16(68, arm ? 0xaa64 : 0x8664, Endian.little);
    data.setUint16(88, 0x20b, Endian.little);
  } else {
    data.setUint32(0, 0x7f454c46);
    data.setUint8(4, 2);
    data.setUint8(5, 1);
    data.setUint16(18, arm ? 183 : 62, Endian.little);
  }
  return data.buffer.asUint8List();
}

void main() {
  for (final platform in ['linux', 'windows']) {
    for (final arm in [true, false]) {
      test(
        'inspect $platform bundle settings and machine type, arm64=$arm',
        () async {
          final root = await Directory.systemTemp.createTemp('kit-bundle');
          addTearDown(() => root.delete(recursive: true));
          final windows = platform == 'windows';
          final example = File('example/update_kit.$platform.yaml');
          final project = await File(p.join(root.path, 'update_kit.yaml'))
              .writeAsString(
                (await example.readAsString()).replaceAll(
                  '-x64',
                  arm ? '-arm64' : '-x64',
                ),
              );
          await File('example/pubspec.yaml')
              .copy(p.join(root.path, 'pubspec.yaml'));
          final config = (await readProject(project)).runtime;
          final entry = windows ? 'demo.exe' : 'demo';
          final runner = File(p.join(root.path, entry));
          final engine = File(
            p.join(
              root.path,
              windows ? 'flutter_windows.dll' : 'lib/libflutter_linux_gtk.so',
            ),
          );
          final asset = File(
            p.join(
              root.path,
              'data',
              'flutter_assets',
              'assets',
              'update_kit.json',
            ),
          );
          await engine.parent.create(recursive: true);
          await asset.parent.create(recursive: true);
          Future<void> check() => checkDesktopBundle(config, root, entry);
          await runner.writeAsBytes(_header(windows, arm));
          await engine.writeAsBytes(_header(windows, arm));
          await asset.writeAsString(jsonEncode(config));
          await check();
          if (windows) {
            final parent = await Directory.systemTemp.createTemp('inno-test');
            addTearDown(() => parent.delete(recursive: true));
            Future<File> prepare(
              String name, [
              WindowsInstaller format = WindowsInstaller.inno,
              WindowsPackaging? options,
            ]) async => prepareWindowsInstaller(
              format: format,
              options: options,
              config: config,
              bundle: root,
              runner: name,
              work: await parent.createTemp('build with spaces '),
            );
            await project.delete();
            await expectLater(prepare(entry), throwsFormatException);
            await File(p.join(root.path, 'data', 'app.so')).writeAsBytes([1]);
            for (final invalid in [
              '../demo.exe',
              'CON.exe',
              'test".exe',
              'a..b.exe',
            ]) {
              await expectLater(prepare(invalid), throwsFormatException);
            }
            if (arm) {
              await expectLater(prepare(entry), throwsFormatException);
            } else {
              final policy = WindowsPackaging.parse(
                {
                  'requiredDlls': ['native_core.dll'],
                  'shortcuts': ['desktop', 'startMenu'],
                  'prerequisites': {
                    'vcRuntime': {},
                    'webView2': {},
                    'dotnetDesktop': {'version': '8.0.5'},
                  },
                },
                'inno',
                root.path,
              );
              Future<File> package() =>
                  prepare(entry, WindowsInstaller.inno, policy);
              await expectLater(package(), throwsFormatException);
              final native = File(p.join(root.path, 'native_core.dll'));
              await native.writeAsBytes(_header(true, true));
              await expectLater(package(), throwsFormatException);
              await native.writeAsBytes(_header(true, false));
              final sourceWithOptions = await (await package()).readAsString();
              expect(
                sourceWithOptions,
                contains(r'{userprograms}\example.desktop'),
              );
              expect(
                sourceWithOptions,
                contains(r'{userdesktop}\example.desktop'),
              );
              expect(sourceWithOptions, contains('Check: not FileExists'));
              expect(sourceWithOptions, contains('PrepareToInstall'));
              expect(sourceWithOptions, contains('HKLM64'));
              expect(sourceWithOptions, contains('HKLM32'));
              expect(sourceWithOptions, contains('HKCU'));
              expect(sourceWithOptions, contains(r'WindowsDesktop.App\8.0.5'));
              expect(sourceWithOptions, isNot(contains('ShellExec')));
              final nsis = await prepare(entry, WindowsInstaller.nsis);
              final nsi = await nsis.readAsString();
              expect(
                nsi,
                contains(
                  r'InstallDir "$LOCALAPPDATA\Programs\example.desktop"',
                ),
              );
              expect(nsi, contains('RequestExecutionLevel user'));
              expect(nsi, contains(r'File /r "payload\*.*"'));
              expect(nsi, contains(r'"$INSTDIR\demo.exe"'));
              expect(nsi, contains('"--force-run"'));
              expect(nsi, isNot(contains(root.path)));
              await expectLater(
                prepare(entry, WindowsInstaller.interactive),
                throwsFormatException,
              );
              final script = await prepare(entry);
              final source = await script.readAsString();
              expect(
                source,
                contains(
                  r'DefaultDirName={localappdata}\Programs\example.desktop',
                ),
              );
              expect(source, contains('PrivilegesRequired=lowest'));
              expect(source, isNot(contains('[Icons]')));
              expect(source, isNot(contains('PrepareToInstall')));
              expect(source, contains('OutputBaseFilename=demo-setup'));
              expect(source, contains(r'Filename: "{app}\demo.exe"'));
              expect(source, contains("'/RELAUNCH'"));
              expect(source, isNot(contains(root.path)));
              await checkDesktopBundle(
                config,
                Directory(p.join(script.parent.path, 'payload')),
                entry,
              );
            }
          }
          if (!windows && !Platform.isWindows) {
            final parent = await Directory.systemTemp.createTemp('appdir-test');
            addTearDown(() => parent.delete(recursive: true));
            await project.delete();
            await File(p.join(root.path, 'lib', 'libapp.so'))
                .writeAsBytes(_header(false, arm));
            final icon = await File(p.join(parent.path, 'icon.png'))
                .writeAsBytes(
                  base64Decode(
                    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
                  ),
                );
            Future<Directory> prepare(Directory work) => prepareAppDir(
              config: config,
              bundle: root,
              runner: entry,
              icon: icon,
              parent: work,
            );
            await expectLater(prepare(root), throwsFormatException);
            await expectLater(prepare(parent), throwsFormatException);
            expect(
              (await Process.run('/bin/chmod', ['755', runner.path])).exitCode,
              0,
            );
            final app = await prepare(parent);
            expect(
              await Link(p.join(app.path, 'AppRun')).target(),
              'usr/bin/demo',
            );
            expect(
              await File(p.join(app.path, 'demo.desktop')).readAsString(),
              contains('Exec=demo\n'),
            );
            await checkDesktopBundle(
              config,
              Directory(p.join(app.path, 'usr', 'bin')),
              entry,
            );
            final secret = await File(p.join(root.path, 'private.key'))
                .writeAsString('do not ship');
            await expectLater(prepare(parent), throwsFormatException);
            await secret.delete();
            await Link(p.join(root.path, 'redirect')).create(parent.path);
            await expectLater(prepare(parent), throwsFormatException);
            await icon.writeAsString('invalid PNG');
            await expectLater(prepare(parent), throwsFormatException);
          }
          await expectLater(
            checkDesktopBundle(config, root, '../$entry'),
            throwsFormatException,
          );
          for (final field in ['app', 'version', 'channel', 'publicKey']) {
            await asset.writeAsString(
              jsonEncode({
                ...config.toJson(),
                field: field == 'publicKey'
                    ? base64Encode(List.filled(32, 1))
                    : 'other',
              }),
            );
            await expectLater(check(), throwsFormatException);
          }
          await asset.writeAsString('x' * 8193);
          await expectLater(check(), throwsFormatException);
          await asset.writeAsString(jsonEncode(config));
          await engine.writeAsBytes(_header(windows, !arm));
          await expectLater(check(), throwsFormatException);
          await engine.writeAsBytes(_header(windows, arm));
          for (final bytes in [
            <int>[0],
            _header(!windows, arm),
            _header(windows, !arm),
            Uint8List(64),
          ]) {
            await runner.writeAsBytes(bytes);
            await expectLater(check(), throwsFormatException);
          }
        },
      );
    }
  }
}
