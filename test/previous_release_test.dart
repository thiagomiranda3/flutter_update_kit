// Verify publisher baseline matching and cache reuse without a live feed.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/previous_release.dart';
import 'package:flutter_update_kit/src/project_config.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root, cache;
  late File manifest, installer;
  late UpdateProject project;
  late SimpleKeyPair key;

  Future<void> prepare({
    String target = 'linux-x64',
    String channel = 'stable',
    String abi = 'demo-1',
    String version = '1.0.0',
    int sequence = 1,
    bool moduleOnly = false,
  }) async {
    final module = await File(p.join(root.path, 'demo.evc'))
        .writeAsString('fixture');
    final release = Release(
      app: 'demo',
      target: target,
      channel: channel,
      abi: abi,
      version: version,
      sequence: sequence,
      module: moduleOnly ? await Artifact.fromFile(module) : null,
      installer: moduleOnly ? null : await Artifact.fromFile(installer),
    );
    await manifest.writeAsString(await release.sign(key));
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('kit-previous-');
    cache = Directory(p.join(root.path, 'cache'));
    manifest = File(p.join(root.path, 'update.json'));
    installer = await File(p.join(root.path, 'demo.AppImage'))
        .writeAsString('original');
    key = await Ed25519().newKeyPair();
    final public = base64Encode((await key.extractPublicKey()).bytes);
    await File(p.join(root.path, 'pubspec.yaml'))
        .writeAsString('version: 2.0.0+5');
    final spec = await File(p.join(root.path, 'update_kit.yaml'))
        .writeAsString('''schema: 1
app: demo
target: linux-x64
publicKey: "$public"
feed: https://example.invalid/demo/update.json
build: {sequence: 2, abi: demo-1, format: appimage, out: dist}
''');
    project = await readProject(spec);
    await prepare();
  });
  tearDown(() => root.delete(recursive: true));

  test('offline cache rechecks bytes and manifest on every lookup', () async {
    Future<PreviousInstaller?> fetch() =>
        fetchPrevious(project, cache, manifest: manifest);
    final first = (await fetch())!;
    expect(first.cached, isFalse);
    expect(p.basename(first.file.path), '${first.digest}.AppImage');
    await installer.delete();
    expect((await fetch())!.cached, isTrue);
    await first.file.writeAsString('modified');
    await expectLater(fetch(), throwsFormatException);
  });

  test(
    'refuse an invalid or incompatible feed before creating any cache',
    () async {
      Future<PreviousInstaller?> fetch() =>
          fetchPrevious(project, cache, manifest: manifest);
      for (final scenario in <Future<void> Function()>[
        () => prepare(target: 'linux-arm64'),
        () => prepare(channel: 'beta'),
        () => prepare(abi: 'demo-2'),
        () => prepare(version: '2.0.0'),
        () => prepare(sequence: 2),
      ]) {
        await scenario();
        await expectLater(fetch(), throwsFormatException);
      }
      await prepare(moduleOnly: true);
      expect(await fetch(), isNull);
      await manifest.writeAsString('broken');
      await expectLater(fetch(), throwsFormatException);
      expect(await cache.exists(), isFalse);
    },
  );

  test('fresh HTTPS manifest, one download, no redirects, never cache damaged bytes', () async {
    var gets = 0;
    var mode = 0;
    final client = MockClient((request) async {
      expect(request.followRedirects, isFalse);
      if (request.url == project.runtime.feed) {
        return http.Response(await manifest.readAsString(), 200);
      }
      expect(
        request.url.toString(),
        'https://example.invalid/demo/demo.AppImage',
      );
      gets++;
      if (mode == 0) return http.Response('modified', 200);
      if (mode == 1) return http.Response('', 302);
      return http.Response('original', 200);
    });
    addTearDown(client.close);
    Future<PreviousInstaller?> fetch() =>
        fetchPrevious(project, cache, client: client);
    await expectLater(fetch(), throwsFormatException);
    mode++;
    await expectLater(fetch(), throwsFormatException);
    expect(await cache.list().toList(), isEmpty);
    mode++;
    expect((await fetch())!.cached, isFalse);
    expect((await fetch())!.cached, isTrue);
    expect(gets, 3);
  });
}
