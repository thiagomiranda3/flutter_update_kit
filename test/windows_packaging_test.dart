// Publisher checks on any host. Run the Windows workflow for actual Inno installation.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/project_config.dart';
import 'package:flutter_update_kit/src/project_doctor.dart';
import 'package:flutter_update_kit/src/windows_packaging.dart';
import 'package:path/path.dart' as p;

void main() {
  test('rejects injected code, ambiguous options and unpinned installers', () {
    for (final invalid in [
      {'scope': 'machine'},
      {
        'shortcuts': ['desktop', 'desktop'],
      },
      {
        'shortcuts': ['desktop;'],
      },
      {
        'requiredDlls': ['../../lib.dll'],
      },
      {
        'requiredDlls': ['native.dll', 'Native.dll'],
      },
      {
        'prerequisites': {'unknown': {}},
      },
      {
        'prerequisites': {
          'webView2': {'installer': 'a.exe'},
        },
      },
      {
        'prerequisites': {
          'vcRuntime': {'args': '/silent'},
        },
      },
      {
        'prerequisites': {
          'dotnetDesktop': {'version': "8.0.1'; Exit;"},
        },
      },
      {
        'prerequisites': {'dotnetDesktop': {}},
      },
      {
        'prerequisites': {
          'vcRuntime': {'sha256': '0' * 64},
        },
      },
    ]) {
      expect(
        () => WindowsPackaging.parse(invalid, 'inno', '.'),
        throwsFormatException,
      );
    }
    expect(
      () => WindowsPackaging.parse(
        {
          'requiredDlls': ['demo.dll'],
        },
        'nsis',
        '.',
      ),
      returnsNormally,
    );
    expect(
      () => WindowsPackaging.parse(
        {
          'shortcuts': ['desktop'],
        },
        'nsis',
        '.',
      ),
      throwsFormatException,
    );
  });

  test(
    'Windows requirements stay private and fail before compilation on damage',
    () async {
      final root = await Directory.systemTemp.createTemp('kit-installer');
      addTearDown(() => root.delete(recursive: true));
      await File(p.join(root.path, 'pubspec.yaml'))
          .writeAsString('version: 1.0.0');
      await Directory(p.join(root.path, 'windows')).create();
      final data = utf8.encode('dummy unsigned file');
      final digest = sha256.convert(data).toString();
      final file = File(p.join(root.path, 'private-vendor.exe'));
      final project = await File(p.join(root.path, 'update_kit.yaml'))
          .writeAsString('''
schema: 1
target: windows-x64
app: demo
publicKey: "${base64Encode(List.filled(32, 8))}"
feed: https://example.invalid/update.json
build:
  format: inno
  out: dist
  windows:
    shortcuts: [startMenu]
    prerequisites:
      vcRuntime:
        installer: private-vendor.exe
        sha256: "$digest"
        thumbprint: "${'A' * 40}"
''');
      final parsed = await readProject(project);
      expect(jsonEncode(parsed.runtime), isNot(contains('private-vendor')));
      expect(jsonEncode(parsed.runtime), isNot(contains(digest)));
      final windows = parsed.build['windows'] as WindowsPackaging;
      final script = windows.preparation;
      expect(script, isNot(contains('private-vendor')));
      expect(script, contains("GetSHA256OfFile(Path), '$digest'"));
      expect(script, contains('IDNO) <> IDYES then Exit'));
      expect(
        script.indexOf('SuppressibleMsgBox'),
        lessThan(script.indexOf('ExtractTemporaryFile')),
      );
      expect(
        script.indexOf('ExtractTemporaryFile'),
        lessThan(script.indexOf('GetSHA256OfFile')),
      );
      expect(
        script.indexOf('GetSHA256OfFile'),
        lessThan(script.indexOf('ShellExec')),
      );
      expect(script, contains('(Status <> 0) or (not HasvcRuntime)'));
      expect((await diagnoseProject(project)).text, contains('prerequisites'));
      await file.writeAsBytes(data);
      await windows.checkPayloads();
      expect(
        (await diagnoseProject(project)).text,
        isNot(contains('prerequisites')),
      );
      await file.writeAsString('tampered');
      await expectLater(windows.stagePayloads(root), throwsFormatException);
      expect((await diagnoseProject(project)).text, contains('prerequisites'));
      expect(
        File(p.join(root.path, 'kit-vcRuntime.exe')).existsSync(),
        isFalse,
      );
    },
  );
}
