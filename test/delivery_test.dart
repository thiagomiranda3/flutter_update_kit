// Signed payload, planner, key migration and private distribution contracts.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/eval.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/logic.dart';
import 'package:flutter_update_kit/overlay.dart';
import 'package:flutter_update_kit/pack.dart';
import 'package:flutter_update_kit/screens.dart';
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late Directory root, base, next;
  late SimpleKeyPair signer;
  late String public;
  setUp(() async {
    root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    base = await root.createTemp();
    next = await root.createTemp();
    signer = await Ed25519().newKeyPair();
    public = base64Encode((await signer.extractPublicKey()).bytes);
  });

  UpdateKit host({
    bool overlay = false,
    String version = '1.0.0',
    String? primary,
    required http.Client client,
    bool github = false,
    int pages = 1,
  }) {
    final kit = UpdateKit(
      app: 'test',
      channel: 'stable',
      target: 'linux-x64',
      current: version,
      abi: 'v1',
      storage: root,
      publicKey: primary ?? public,
      additionalPublicKeys: primary == null ? [] : [public],
      overlays: overlay,
      client: client,
      github: github
          ? GitHubReleases(
              owner: 'org',
              maxPages: pages,
              repository: 'test',
              manifest: 'update.json',
            )
          : null,
      feed: github ? null : Uri.https('example.org', '/update.json'),
      accessToken: () async => 'short-lived',
    );
    addTearDown(kit.dispose);
    return kit;
  }

  Future<String> sign(File module) async => Release(
    app: 'test',
    channel: 'stable',
    target: 'linux-x64',
    version: '2.0.0',
    baseline: '1.0.0',
    mandatory: true,
    abi: 'v1',
    module: await Artifact.fromFile(module),
  ).sign(signer);

  test('asset update respects baseline, key overlap, host allowlist and mandatory flag', () async {
    const asset = 'assets/theme.json';
    const allowed = {asset};
    await Directory('${next.path}/assets').create();
    await File('${next.path}/$asset').writeAsString('{"mode":"green"}');
    final result = await plan(base, next, assets: allowed);
    expect(result.delivery, Delivery.overlay);
    final file = (await pack(result, next, await root.createTemp()))!;
    final manifest = await sign(file);
    final client = MockClient((r) async {
      expect(r.followRedirects, isFalse);
      expect(r.headers['Authorization'], 'Bearer short-lived');
      return r.url.path.endsWith('json')
          ? http.Response(manifest, 200)
          : http.Response.bytes(await file.readAsBytes(), 200);
    });
    final old = await Ed25519().newKeyPair();
    final kit = host(
      client: client,
      overlay: true,
      primary: base64Encode((await old.extractPublicKey()).bytes),
    );
    expect(
      await host(client: client, overlay: true, version: '1.0.1').check(),
      isNull,
    );
    expect(await host(client: client).check(), isNull);
    await kit.skip('2.0.0');
    final update = (await kit.check())!;
    expect(update.release.mandatory, isTrue);
    await kit.download(update);
    // An incorrect entry point must leave the pending resource trial intact.
    expect(() => kit.bootDart<Object>(), throwsStateError);
    expect(
      () => kit.bootLogic<Object?>(validate: (value) => value),
      throwsStateError,
    );
    expect(() => kit.bootScreen(actions: {}), throwsStateError);
    expect(
      () => kit.bootService<int>(sample: {}, accepts: (_) => true),
      throwsArgumentError,
    );
    expect((await kit.recoveryStatus()).pending?.version, '2.0.0');
    final assets = (await kit.bootAssets(allowed: allowed))!;
    expect(await assets.value.loadString(asset), '{"mode":"green"}');
    await kit.confirm();
    expect(await kit.bootAssets(allowed: {}), isNull);
    await File('${next.path}/unknown').writeAsString('native');
    expect((await plan(base, next, assets: allowed)).delivery, Delivery.native);
    expect((await plan(next, base, assets: allowed)).delivery, Delivery.native);
    expect((await plan(next, next)).delivery, Delivery.unchanged);
  });

  for (final action in ['accept', 'veto', 'cancel', 'damage', 'invalid']) {
    test('live overlay presentation and journal agree after $action', () async {
      const asset = 'assets/pt.arb';
      var revision = 1;
      var label = 'Bundled';
      var restores = 0;
      final file = File('${next.path}/strings.overlay');
      final client = MockClient((request) async {
        if (request.url.path.endsWith('.overlay')) {
          return http.Response.bytes(await file.readAsBytes(), 200);
        }
        final value = action == 'invalid' && revision == 2
            ? 42
            : 'Label $revision';
        await file.writeAsString(
          jsonEncode({
            asset: base64Encode(utf8.encode(jsonEncode({'title': value}))),
          }),
        );
        return http.Response(
          await Release(
            app: 'test',
            channel: 'stable',
            target: 'linux-x64',
            version: '1.$revision.0',
            sequence: revision,
            baseline: '1.0.0',
            abi: 'v1',
            module: await Artifact.fromFile(file),
          ).sign(signer),
          200,
        );
      });
      final kit = host(overlay: true, client: client);
      Future<String?> activate() async {
        final saved = label;
        late String nextLabel;
        return kit.activateAssets(
          allowed: {asset},
          validate: (bundle) async {
            nextLabel = (await bundle.translations(asset, {'title'}))['title']!;
          },
          present: (module) async {
            expect(module.trial, revision == 1 || action != 'invalid');
            label = nextLabel;
            await expectLater(kit.check(), throwsStateError);
            await expectLater(kit.confirm(), throwsStateError);
            if (revision == 1) return;
            if (action == 'veto') throw StateError('host failed');
            if (action == 'cancel') kit.cancel();
            if (action == 'damage') {
              final staged = await root
                  .list(recursive: true)
                  .where(
                    (node) =>
                        node is File &&
                        node.path.endsWith('.overlay') &&
                        !FileSystemEntity.identicalSync(node.path, file.path),
                  )
                  .where(
                    (node) =>
                        (node as File).readAsStringSync() ==
                        file.readAsStringSync(),
                  )
                  .single;
              final original = await file.readAsString();
              await (staged as File).writeAsString('changed');
              expect(await file.readAsString(), original);
            }
          },
          restore: () async {
            restores++;
            label = saved;
          },
        );
      }

      expect(await activate(), isNull);
      await kit.download((await kit.check())!);
      expect(await activate(), '1.1.0');
      expect(label, 'Label 1');
      revision = 2;
      await kit.download((await kit.check())!);
      switch (action) {
        case 'veto':
          await expectLater(activate(), throwsStateError);
        case 'cancel':
          await expectLater(
            activate(),
            throwsA(isA<http.RequestAbortedException>()),
          );
        case 'damage':
          await expectLater(activate(), throwsFormatException);
        case 'invalid':
          expect(await activate(), '1.1.0');
        default:
          expect(await activate(), '1.2.0');
      }
      final saved = action == 'accept' ? 2 : 1;
      expect(label, 'Label $saved');
      expect(restores, action == 'accept' || action == 'invalid' ? 0 : 1);
      // A presentation failure while reopening the active selection must
      // restore the host while leaving the confirmed journal untouched.
      await expectLater(
        kit.activateAssets(
          allowed: {asset},
          present: (module) async {
            expect(module.trial, isFalse);
            label = 'Temporary';
            throw StateError('Host unavailable');
          },
          restore: () async {
            label = 'Label $saved';
          },
        ),
        throwsStateError,
      );
      final state = await kit.recoveryStatus();
      expect(state.trial, isNull);
      expect(state.active?.version, '1.$saved.0');
      final restart = host(
        overlay: true,
        client: MockClient((_) async => fail('Must be offline')),
      );
      final loaded = (await restart.bootAssets(allowed: {asset}))!;
      expect(loaded.trial, isFalse);
      expect(
        (await loaded.value.translations(asset, {'title'}))['title'],
        label,
      );
    });
  }

  for (final status in [403, 429]) {
    test(
      'GitHub $status observes the server reset despite a skewed local clock',
      () async {
        final remote = DateTime.utc(2020);
        var calls = 0;
        final kit = host(
          github: true,
          client: MockClient((r) async {
            calls++;
            return http.Response(
              '',
              status,
              headers: {
                'X-RateLimit-Remaining': '0',
                'X-RateLimit-Reset':
                    '${remote.millisecondsSinceEpoch ~/ 1000 + 300}',
                'Date': HttpDate.format(remote),
                'Retry-After': '1',
              },
            );
          }),
        );
        expect(kit.feedRetryAt, isNull);
        for (var i = 0; i < 2; i++) {
          await expectLater(
            kit.check(),
            throwsA(
              isA<UpdateHttpException>()
                  .having((e) => e.statusCode, 'status', status)
                  .having((e) => e.fromCooldown, 'cached', i == 1)
                  .having((e) => e.retryAt, 'reset', isNotNull),
            ),
          );
        }
        expect(calls, 1);
        expect(kit.feedRetryAt!.isUtc, isTrue);
        expect(
          kit.feedRetryAt!.difference(DateTime.now()).inSeconds,
          inInclusiveRange(295, 300),
        );
      },
    );
  }

  test('GitHub secondary cooldown does not reinterpret an ordinary permission denial', () async {
    var calls = 0;
    final kit = host(
      github: true,
      client: MockClient((r) async {
        calls++;
        return http.Response('', calls == 1 ? 403 : 429);
      }),
    );
    await expectLater(kit.check(), throwsA(isA<HttpException>()));
    expect(kit.feedRetryAt, isNull);
    await expectLater(kit.check(), throwsA(isA<HttpException>()));
    expect(
      kit.feedRetryAt!.difference(DateTime.now()).inSeconds,
      inInclusiveRange(55, 60),
    );
    expect(calls, 2);
  });

  test(
    'private GitHub selects across pages and pins the matching asset IDs',
    () async {
      final file = await File('${next.path}/main.evc').writeAsString('code');
      final manifest = await sign(file);
      final seen = <String>[];
      Map<String, dynamic> entry(String tag, int id) => {
        'draft': false,
        'prerelease': false,
        'tag_name': tag,
        'assets': [
          {'name': 'update.json', 'id': id, 'state': 'uploaded'},
          {'name': 'main.evc', 'id': id + 1, 'state': 'uploaded'},
        ],
      };
      final client = MockClient((r) async {
        expect(r.url.host, 'api.github.com');
        expect(r.followRedirects, isFalse);
        expect(r.headers['Authorization'], 'Bearer short-lived');
        if (r.url.path.endsWith('/releases')) {
          expect(r.headers['Accept'], 'application/vnd.github+json');
          seen.add(r.url.query);
          final page = r.url.queryParameters['page'];
          return http.Response(
            jsonEncode(
              page == null
                  ? [
                      entry('v1.1.0', 1),
                      ...List.filled(29, entry('v3.0.0-beta.1', 3)),
                    ]
                  : [entry('v2.0.0', 5)],
            ),
            200,
            headers: {'link': '<https://example.invalid/next>; rel="next"'},
          );
        }
        expect(r.headers['Accept'], 'application/octet-stream');
        final id = r.url.pathSegments.last;
        seen.add(id);
        return id == '5'
            ? http.Response(manifest, 200)
            : http.Response.bytes(await file.readAsBytes(), 200);
      });
      final kit = host(client: client, github: true, pages: 4);
      await kit.download((await kit.check())!);
      expect(seen, ['', 'page=2&per_page=30', '5', '6']);
    },
  );

  test(
    'GitHub listing stops at the configured bound and rejects redirects',
    () async {
      var count = 0;
      final client = MockClient((r) async {
        count++;
        if (count > 2) {
          return http.Response(
            '',
            302,
            headers: {
              'location':
                  'https://release-assets.githubusercontent.com/listing',
            },
          );
        }
        return http.Response(jsonEncode(List.filled(30, {'draft': true})), 200);
      });
      for (final limit in [0, 11]) {
        expect(
          () => host(client: client, github: true, pages: limit),
          throwsFormatException,
        );
      }
      final kit = host(client: client, github: true, pages: 2);
      expect(await kit.check(), isNull);
      expect(count, 2);
      await expectLater(kit.check(), throwsA(isA<HttpException>()));
      expect(count, 3);
    },
  );

  for (final failure in ['page', 'redirect', 'headers', 'stream', 'abort']) {
    test(
      'private GitHub $failure errors omit signed URLs and payloads',
      () async {
        const secret = 'test-private-value';
        const cdn = 'release-assets.githubusercontent.com';
        final client = MockClient.streaming((req, _) async {
          if (req.url.path.endsWith('/releases')) {
            final body = failure == 'page'
                ? secret
                : jsonEncode([
                    {
                      'draft': false,
                      'prerelease': false,
                      'tag_name': 'v2.0.0',
                      'assets': [
                        {'name': 'update.json', 'id': 9, 'state': 'uploaded'},
                      ],
                    },
                  ]);
            return http.StreamedResponse(Stream.value(utf8.encode(body)), 200);
          }
          if (req.url.host == 'api.github.com') {
            final redirect = failure == 'redirect'
                ? 'https://[malformed-$secret'
                : 'https://$cdn/release?signature=$secret';
            return http.StreamedResponse(
              const Stream.empty(),
              302,
              headers: {'location': redirect},
            );
          }
          expect(req.url.host, cdn);
          expect(req.headers['authorization'], isNull);
          final error = http.ClientException('Failed ${req.url}', req.url);
          if (failure == 'headers') throw error;
          if (failure == 'abort') throw http.RequestAbortedException(req.url);
          return http.StreamedResponse(Stream.error(error), 200);
        });
        final kit = host(client: client, github: true);
        final event = kit.events.firstWhere(
          (event) =>
              event.phase == Phase.failed || event.phase == Phase.cancelled,
        );
        final matcher = switch (failure) {
          'page' || 'redirect' => isA<FormatException>(),
          'abort' => isA<http.RequestAbortedException>(),
          _ => isA<http.ClientException>(),
        };
        await expectLater(kit.check(), throwsA(matcher));
        final terminal = await event;
        expect(terminal.error.toString(), isNot(contains(secret)));
        expect(
          terminal.phase,
          failure == 'abort' ? Phase.cancelled : Phase.failed,
        );
      },
    );
  }

  test(
    'private GitHub assets use numeric IDs and drop auth on CDN redirect',
    () async {
      await File('${next.path}/screen.dart').writeAsString(
        'String main() => \'{"title":"News","items":[{"type":"button","action":"ok","text":"OK"}]}\';',
      );
      final result = await plan(base, next, entry: 'screen.dart');
      expect(result.delivery, Delivery.logic);
      final file = (await pack(result, next, await root.createTemp()))!;
      final manifest = await sign(file);
      final client = MockClient((r) async {
        if (r.url.host == 'release-assets.githubusercontent.com') {
          expect(r.headers['Authorization'], isNull);
          return http.Response.bytes(await file.readAsBytes(), 200);
        }
        expect(r.url.host, 'api.github.com');
        expect(r.headers['Authorization'], 'Bearer short-lived');
        if (r.url.path.endsWith('/releases')) {
          return http.Response(
            jsonEncode([
              {
                'draft': false,
                'prerelease': false,
                'tag_name': 'v2.0.0',
                'assets': [
                  {'name': 'update.json', 'id': 9, 'state': 'uploaded'},
                  {'name': 'main.evc', 'id': 10, 'state': 'uploaded'},
                ],
              },
            ]),
            200,
          );
        }
        if (r.url.path.endsWith('/9')) return http.Response(manifest, 200);
        expect(r.url.path, endsWith('/10'));
        return http.Response(
          '',
          302,
          headers: {
            'location': 'https://release-assets.githubusercontent.com/release',
          },
        );
      });
      final kit = host(client: client, github: true);
      await kit.download((await kit.check())!);
      final screen = await kit.bootScreen(actions: {'ok': () {}});
      expect(screen?.value.title, 'News');
      await kit.confirm();
      expect(await kit.bootScreen(actions: {}), isNull);
    },
  );

  test(
    'read translations, theme and image from an immutable allowlist',
    () async {
      const labels = 'assets/pt.arb',
          theme = 'assets/theme.json',
          image = 'assets/icon.png';
      final data = {
        labels: base64Encode(utf8.encode('{"title":"Novo"}')),
        theme: base64Encode(utf8.encode('{"dark":true}')),
        image: base64Encode([1, 2]),
      };
      final bundle = OverlayAssets.decode(
        utf8.encode(jsonEncode(data)),
        allowed: {labels, theme, image},
      );
      expect(await bundle.translations(labels, {'title'}), {'title': 'Novo'});
      expect(await bundle.theme(theme, (data) => data['dark'] as bool), isTrue);
      expect((await bundle.load(image)).getUint8(1), 2);
      expect(() => bundle.registerFont('unknown.ttf'), throwsFormatException);
      await expectLater(
        bundle.translations(labels, {'missing'}),
        throwsFormatException,
      );
    },
  );
  test(
    'large overlays preserve revision, resource validation and host fallback',
    () async {
      const name = 'assets/theme.json';
      final data = utf8.encode(jsonEncode({'title': 'é' * 540000}));
      final encoded = utf8.encode(jsonEncode({name: base64Encode(data)}));
      final resource = await File('${next.path}/assets.overlay')
          .writeAsBytes(encoded);
      final envelope = await sign(resource);
      final kit = host(
        overlay: true,
        client: MockClient(
          (r) async => r.url.path.endsWith('json')
              ? http.Response(envelope, 200)
              : http.Response.bytes(encoded, 200),
        ),
      );
      await kit.download((await kit.check())!);
      final keys = {name};
      final parent = _LocalBundle();
      addTearDown(parent.close);
      final loading = kit.bootAssets(
        allowed: keys,
        parent: parent,
        validate: (bundle) async {
          expect(
            await bundle.theme(name, (map) => (map['title'] as String).length),
            540000,
          );
        },
      );
      keys.clear();
      final loaded = (await loading)!;
      expect(
        loaded.value.revision,
        OverlayAssets.decode(encoded, allowed: {name}).revision,
      );
      expect(loaded.value.parent, same(parent));
      expect(await loaded.value.loadString('local'), 'local');
      await kit.confirm();
      await expectLater(
        OverlayAssets.decodeAsync(encoded, allowed: {}),
        throwsFormatException,
      );
    },
  );

  test('malformed resources fail without echoing private content', () async {
    const keys = {'flags.json', 'pt.arb'};
    final failure = throwsA(
      isA<FormatException>().having(
        (e) => e.toString(),
        'safe message',
        isNot(contains('private')),
      ),
    );
    for (final encoded in [
      'null',
      '["private"]',
      '{"private"',
      '{"flags.json":42}',
      '{"flags.json":"private!"}',
      '{"flags.json":null}',
    ]) {
      expect(
        () => OverlayAssets.decode(utf8.encode(encoded), allowed: keys),
        failure,
      );
    }
    for (final raw in [
      utf8.encode('["private"]'),
      utf8.encode('{"private"'),
      utf8.encode('null'),
      [255],
    ]) {
      final bundle = OverlayAssets.decode(
        utf8.encode(
          jsonEncode({for (final key in keys) key: base64Encode(raw)}),
        ),
        allowed: keys,
      );
      await expectLater(bundle.flags('flags.json', {}), failure);
      await expectLater(bundle.translations('pt.arb', {'title'}), failure);
      await expectLater(
        bundle.theme('flags.json', (_) => fail('invalid theme')),
        failure,
      );
    }
  });

  testWidgets('screen actions use only callbacks provided by the host', (
    tester,
  ) async {
    var count = 0;
    final screen = ModuleScreen.parse(
      {
        'title': 'News',
        'items': [
          {'type': 'button', 'text': 'OK', 'action': 'ok'},
        ],
      },
      {'ok': () => count++},
    );
    await tester.pumpWidget(MaterialApp(home: screen));
    await tester.tap(find.text('OK'));
    expect(count, 1);
  });

  test('installer extensions match the target system', () {
    for (final ext in ['deb', 'rpm', 'msix']) {
      final artifact = Artifact('app.$ext', 8, '0' * 64);
      Release(
        app: 'app',
        channel: 'stable',
        target: ext == 'msix' ? 'windows-x64' : 'linux-x64',
        version: '1.0.0',
        installer: artifact,
      );
      expect(
        () => Release(
          app: 'app',
          channel: 'stable',
          target: 'macos-arm64',
          version: '1.0.0',
          installer: artifact,
        ),
        throwsFormatException,
      );
    }
  });
}

// A fallback bundle with an unsendable field must stay on the host isolate.
class _LocalBundle extends CachingAssetBundle {
  final _port = ReceivePort();
  void close() => _port.close();

  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(utf8.encode(key));
}
