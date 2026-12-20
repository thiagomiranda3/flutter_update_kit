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

  test(
    'GitHub pins the release tag, drops credentials and verifies cache',
    () async {
      final spec = File(p.join(root.path, 'update_kit.yaml'));
      await spec.writeAsString(
        (await spec.readAsString()).replaceFirst(
          'feed: https://example.invalid/demo/update.json',
          'github: {owner: org, repository: demo, maxPages: 2}',
        ),
      );
      project = await readProject(spec);
      var tag = 'v1.0.0';
      var downloads = 0;
      final client = MockClient((request) async {
        expect(request.followRedirects, isFalse);
        if (request.url.host == 'release-assets.githubusercontent.com') {
          expect(request.headers.containsKey('authorization'), isFalse);
          downloads++;
          return http.Response('original', 200);
        }
        expect(request.url.host, 'api.github.com');
        expect(request.headers['authorization'], 'Bearer private');
        if (request.url.path.endsWith('/assets/1')) {
          return http.Response(await manifest.readAsString(), 200);
        }
        if (request.url.path.endsWith('/assets/2')) {
          return http.Response(
            '',
            302,
            headers: {
              'location': 'https://release-assets.githubusercontent.com/object',
            },
          );
        }
        if (request.url.query.isEmpty) {
          return http.Response(
            jsonEncode(List.filled(30, {'draft': true})),
            200,
          );
        }
        expect(request.url.queryParameters['page'], '2');
        return http.Response(
          jsonEncode([
            if (tag.isNotEmpty)
              {
                'tag_name': tag,
                'draft': false,
                'prerelease': false,
                'assets': [
                  {'id': 1, 'name': 'update.json', 'state': 'uploaded'},
                  {'id': 2, 'name': 'demo.AppImage', 'state': 'uploaded'},
                ],
              },
          ]),
          200,
        );
      });
      addTearDown(client.close);
      Future<PreviousInstaller?> lookup() => fetchPrevious(
        project,
        cache,
        client: client,
        accessToken: () async => 'private',
      );
      expect((await lookup())!.cached, isFalse);
      expect((await lookup())!.cached, isTrue);
      expect(downloads, 1);
      tag = 'v1.1.0';
      await expectLater(lookup(), throwsFormatException);
      tag = '';
      expect(await lookup(), isNull);
    },
  );

  for (final gitlab in [true, false]) {
    test(
      'repository discovery gitlab=$gitlab pins assets and never forwards API credentials',
      () async {
        final endpoint = Uri.https(
          'api.invalid',
          gitlab
              ? '/api/v4/projects/7/releases'
              : '/api/v1/repos/org/demo/releases',
        );
        var status = 429;
        var attempts = 0;
        final client = MockClient((request) async {
          expect(request.followRedirects, isFalse);
          if (request.url.host == 'api.invalid') {
            expect(
              request.headers[gitlab ? 'PRIVATE-TOKEN' : 'Authorization'],
              gitlab ? 'private' : 'token private',
            );
            if (status != 200) return http.Response('secret', status);
            if (request.url.queryParameters['page'] == '1') {
              return http.Response(
                jsonEncode(List.filled(30, {'draft': true})),
                200,
              );
            }
            final assets = [
              for (final name in ['demo.AppImage', 'update.json'])
                {
                  'name': name,
                  gitlab ? 'url' : 'browser_download_url':
                      'https://example.invalid/v1/$name',
                },
            ];
            return http.Response(
              jsonEncode([
                {
                  'draft': false,
                  'prerelease': false,
                  'tag_name': 'v1.0.0',
                  'assets': gitlab ? {'links': assets} : assets,
                },
              ]),
              200,
            );
          }
          expect(request.headers.keys, isNot(contains('authorization')));
          expect(request.headers.keys, isNot(contains('private-token')));
          if (request.url.path == '/v1/update.json') {
            return http.Response(await manifest.readAsString(), 200);
          }
          expect(request.url.path, '/v1/demo.AppImage');
          return http.Response(++attempts == 1 ? 'partial' : 'original', 200);
        });
        addTearDown(client.close);
        Future<PreviousInstaller?> lookup() => fetchPrevious(
          project,
          cache,
          client: client,
          repositoryApi: endpoint,
          gitlab: gitlab,
          accessToken: () async => 'private',
        );
        await expectLater(lookup(), throwsFormatException);
        status = 302;
        await expectLater(lookup(), throwsFormatException);
        status = 200;
        await expectLater(lookup(), throwsFormatException);
        expect((await lookup())!.cached, isFalse);
        expect((await lookup())!.cached, isTrue);
        expect(attempts, 2);
      },
    );
  }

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
