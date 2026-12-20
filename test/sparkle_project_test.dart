import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/project_config.dart';
import 'package:flutter_update_kit/src/project_doctor.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'Sparkle settings stay publisher-only and require a numeric build',
    () async {
      final root = await Directory.systemTemp.createTemp('kit-project-');
      addTearDown(() => root.delete(recursive: true));
      final spec = await File('example/pubspec.yaml')
          .copy(p.join(root.path, 'pubspec.yaml'));
      final config = await File('example/update_kit.macos.yaml')
          .copy(p.join(root.path, 'update_kit.yaml'));
      final original = await config.readAsString();
      final mac = (await readSparkleProject(config))!;
      expect(mac.version, '1.0.0+1');
      expect(
        mac.feed.resolve('.').toString(),
        'https://updates.example.invalid/stable/',
      );
      expect(mac.sdk, p.join(root.path, 'tools', 'Sparkle', 'bin'));
      expect(mac.requireStaple, isTrue);
      await expectLater(readProject(config), throwsFormatException);
      final doctor = await diagnoseProject(config);
      expect(doctor.failed, isTrue);
      expect(doctor.text, contains('BinaryDelta'));
      expect(jsonEncode(doctor), isNot(contains(root.path)));
      for (final invalid in [
        original.replaceFirst('appcast.xml', 'appcast.xml?token=PRIVATE'),
        original.replaceFirst('requireStaple: true', 'requireStaple: 1'),
        original.replaceFirst('macos-universal', 'macos-other'),
        '$original  secret: PRIVATE',
      ]) {
        await config.writeAsString(invalid);
        await expectLater(readSparkleProject(config), throwsFormatException);
        expect(
          jsonEncode(await diagnoseProject(config)),
          isNot(contains('PRIVATE')),
        );
      }
      await config.writeAsString(original);
      await spec.writeAsString('version: 1.2.3\n');
      await expectLater(readSparkleProject(config), throwsFormatException);
    },
  );
}
