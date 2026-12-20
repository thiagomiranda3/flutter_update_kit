// Header and asset matching for the offline desktop build check.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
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
