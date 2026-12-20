// Exercise publication diagnostics without contacting a live server.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/project_config.dart';
import 'package:flutter_update_kit/src/project_doctor.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late File file;
  late SimpleKeyPair key;
  const url = 'https://example.invalid/test/update.json';
  setUp(() async {
    root = await Directory.systemTemp.createTemp('kit-doctor');
    await Directory(p.join(root.path, 'linux')).create();
    await File(p.join(root.path, 'pubspec.yaml'))
        .writeAsString('version: 1.0.0+1\n');
    file = File(p.join(root.path, 'update_kit.yaml'));
    key = await Ed25519().newKeyPair();
    await initProject(
      root,
      'demo',
      'linux-x64',
      url,
      base64Encode((await key.extractPublicKey()).bytes),
    );
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'default doctor stays offline and reports missing files, tools and target',
    () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response('', 400);
      });
      expect((await diagnoseProject(file, client: client)).failed, isFalse);
      await Directory(p.join(root.path, 'linux'))
          .rename(p.join(root.path, 'other'));
      await file.writeAsString('''build:
  installer: missing.AppImage
  zstdPath: missing-tool
  fastCdc: true
  base: old
  next: new
  out: other
''', mode: FileMode.append);
      final report = await diagnoseProject(file, probe: true, client: client);
      expect(calls, 0);
      expect(report.failed, isTrue);
      final data = jsonDecode(jsonEncode(report));
      expect(data['schema'], 1);
      expect(data['ok'], false);
      expect(
        (data['checks'] as List).map((c) => c['code']),
        containsAll([
          'target',
          'installer',
          'zstdPath',
          'base',
          'next',
          'output',
          'probe',
        ]),
      );
      expect(report.text, isNot(contains(root.path)));
      await file.writeAsString('secret: private-material');
      final rejected = await diagnoseProject(file, probe: true, client: client);
      expect(rejected.failed, isTrue);
      expect(jsonEncode(rejected), isNot(contains('private-material')));
      expect(calls, 0);
    },
  );

  test(
    'doctor inspects generated package prerequisites without executing them',
    () async {
      await file.writeAsString('''build:
  format: appimage
  out: release/dist
  packaging:
    bundle: release
    runner: demo
    tool: private-missing
    icon: private-icon
    runtime: private-runtime
''', mode: FileMode.append);
      final report = await diagnoseProject(file);
      expect(report.failed, isTrue);
      expect(jsonEncode(report), isNot(contains('private-')));
      final checks = report.toJson()['checks'] as List;
      expect(
        checks.map((c) => c['code']),
        containsAll([
          'tool',
          'runtime',
          'icon',
          'bundle',
          'output',
          if (!Platform.isLinux) 'host',
        ]),
      );
      expect(await Directory(p.join(root.path, 'release')).exists(), isFalse);
    },
  );

  for (final mode in [
    'ok',
    'ignored',
    'wrong-size',
    'redirect',
    'foreign-app',
    'wrong-key',
    'stale-policy',
    'oversize',
    'truncated',
  ]) {
    test('probe verifies the feed and checks the exact range, $mode', () async {
      final bytes = await File(p.join(root.path, 'demo.AppImage'))
          .writeAsBytes([1, 2, 3]);
      final release = Release(
        app: mode == 'foreign-app' ? 'other' : 'demo',
        channel: 'stable',
        target: 'linux-x64',
        version: '2.0.0',
        installer: await Artifact.fromFile(bytes),
      );
      final signed = await release.sign(
        mode == 'wrong-key' ? await Ed25519().newKeyPair() : key,
      );
      if (mode == 'stale-policy') {
        await file.writeAsString(
          'policy: {minimumSequence: 1}\n',
          mode: FileMode.append,
        );
      }
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.toString() == url) {
          return http.Response(
            mode == 'oversize' ? 'x' * (Release.maxManifestBytes + 1) : signed,
            200,
          );
        }
        if (mode == 'redirect') {
          return http.Response(
            '',
            302,
            headers: {'location': 'https://other.invalid/auth'},
          );
        }
        if (mode == 'ignored') return http.Response('private-body', 200);
        return http.Response.bytes(
          mode == 'truncated' ? [] : [1],
          206,
          headers: {
            'content-range': mode == 'wrong-size'
                ? 'bytes 0-0/5'
                : 'bytes 0-0/3',
          },
        );
      });
      final report = await diagnoseProject(file, probe: true, client: client);
      expect(report.failed, mode != 'ok');
      expect(jsonEncode(report), isNot(contains('private-body')));
      expect(
        requests,
        hasLength(
          [
                'foreign-app',
                'wrong-key',
                'oversize',
                'stale-policy',
              ].contains(mode)
              ? 1
              : 2,
        ),
      );
      for (final r in requests) {
        expect(r.followRedirects, isFalse);
        expect(r.headers['Authorization'], isNull);
        expect(r.url.host, 'example.invalid');
      }
      if (requests.length == 2) {
        expect(requests.last.url.path, '/test/demo.AppImage');
        expect(requests.last.headers['Range'], 'bytes=0-0');
        expect(report.text, contains('range'));
      }
    });
  }
}
