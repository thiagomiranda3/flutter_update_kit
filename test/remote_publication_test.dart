// Signed staging inventories and deliberately mismatched HTTP responses.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:flutter_update_kit/src/remote_publication.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void main() {
  final feed = Uri.parse('https://host.test:8443/beta/update.json');
  const installer = 'app.exe';
  const payload = [10, 20, 30];
  const sidecar = [40, 41, 42, 43, 44];
  String digest(List<int> bytes) => sha256.convert(bytes).toString();
  Artifact asset(String name) =>
      Artifact(name, payload.length, digest(payload));
  late Publication plain, module, patch, framed, sparkle;

  setUpAll(() async {
    final root = await Directory.systemTemp.createTemp('kit-remote-');
    addTearDown(() => root.delete(recursive: true));
    final signer = await Ed25519().newKeyPair();
    Future<Publication> build({
      Artifact? setup,
      Artifact? module,
      Artifact? aot,
      bool sparkle = false,
    }) async {
      final release = Release(
        app: 'test',
        target: sparkle ? 'macos-arm64' : 'windows-x64',
        channel: 'beta',
        sequence: 2,
        baseline: '1.0.0',
        version: '2.0.0',
        abi: 'test',
        installer: setup,
        module: module,
        aot: aot,
        sparkle: sparkle,
      );
      final file = await File(p.join(root.path, 'update.json'))
          .writeAsString(await release.sign(signer));
      return Publication.open(file, await signer.extractPublicKey());
    }

    plain = await build(setup: asset(installer));
    module = await build(module: asset('demo.overlay'));
    patch = await build(setup: asset(installer), aot: asset('demo.aot'));
    sparkle = await build(sparkle: true);
    final first = Uint8List(ContentChunk.minimum);
    final bytes = [...first, 7];
    framed = await build(
      setup: Artifact(
        installer,
        bytes.length,
        digest(bytes),
        chunks: [
          ContentChunk(
            first.length,
            digest(first),
            2,
            digest(sidecar.sublist(0, 2)),
          ),
          ContentChunk(1, digest([7]), 3, digest(sidecar.sublist(2))),
        ],
      ),
    );
  });

  test(
    'private promotion checks use exact grants for feed, body and range',
    () async {
      final grants = {
        'update.json': '$feed?access=secret',
        installer: '${feed.resolve(installer)}?token=secret',
      };
      final calls = <String?>[];
      final client = MockClient((req) async {
        expect(req.followRedirects, isFalse);
        expect(req.url.toString(), grants[req.url.pathSegments.last]);
        final range = req.headers['range'];
        calls.add(range);
        if (req.url.path == feed.path) {
          return http.Response(plain.envelope, 200);
        }
        if (range == null) return http.Response.bytes(payload, 200);
        return http.Response.bytes(
          [payload.first],
          206,
          headers: {'content-range': 'bytes 0-0/3'},
        );
      });
      for (final wrong in [
        '',
        'https://elsewhere.test/app.exe?t=secret',
        '${feed.resolve(installer)}?t=secret#fragment',
        '${feed.resolve("other")}/../app.exe?t=secret',
      ]) {
        await expectLater(
          verifyRemoteAssets(
            plain,
            feed,
            client,
            live: true,
            getGrants: {...grants, installer: wrong},
          ),
          throwsFormatException,
        );
      }
      expect(calls, isEmpty);
      await verifyRemoteAssets(
        plain,
        feed,
        client,
        live: true,
        getGrants: grants,
      );
      expect(calls, [null, null, 'bytes=0-0']);
      final expired = MockClient(
        (req) async => throw http.ClientException('expired ${req.url}'),
      );
      await expectLater(
        verifyRemoteAssets(plain, feed, expired, getGrants: grants),
        throwsA(
          isA<FormatException>().having(
            (e) => e.toString(),
            'redacted',
            isNot(contains('secret')),
          ),
        ),
      );
    },
  );

  test(
    'only signed assets are fetched directly, never the live feed',
    () async {
      final calls = <(Uri, String?)>[];
      final client = MockClient((request) async {
        final range = request.headers['range'];
        calls.add((request.url, range));
        expect(request.method, 'GET');
        expect(request.followRedirects, isFalse);
        expect(request.headers['accept-encoding'], 'identity');
        expect(request.headers, isNot(contains('authorization')));
        if (range == null) return http.Response.bytes(payload, 200);
        return http.Response.bytes(
          [payload.first],
          206,
          headers: {'content-range': 'bytes 0-0/3'},
        );
      });
      await verifyRemoteAssets(module, feed, client);
      await verifyRemoteAssets(patch, feed, client);
      expect(calls, [
        (feed.resolve('demo.overlay'), null),
        (feed.resolve(installer), null),
        (feed.resolve(installer), 'bytes=0-0'),
        (feed.resolve('demo.aot'), null),
      ]);
    },
  );

  test(
    'live checks detect a stale feed before requesting any assets',
    () async {
      var stale = true;
      final client = MockClient((request) async {
        if (request.url == feed) {
          return http.Response(stale ? plain.envelope : module.envelope, 200);
        }
        expect(stale, isFalse);
        return http.Response.bytes(payload, 200);
      });
      await expectLater(
        verifyRemoteAssets(module, feed, client, live: true),
        throwsFormatException,
      );
      stale = false;
      await verifyRemoteAssets(module, feed, client, live: true);
    },
  );

  test('authenticates every compressed frame across HTTP boundaries', () async {
    final calls = <(String, String?)>[];
    var served = sidecar;
    final client = MockClient.streaming((request, _) async {
      final name = request.url.pathSegments.last;
      final range = request.headers['range'];
      calls.add((name, range));
      final zstd = name == '$installer.zst';
      final size = zstd ? sidecar.length : ContentChunk.minimum + 1;
      if (range != null) {
        return http.StreamedResponse(
          Stream.value([zstd ? sidecar.first : 0]),
          206,
          contentLength: 1,
          headers: {'content-range': 'bytes 0-0/$size'},
        );
      }
      return http.StreamedResponse(
        Stream.fromIterable(
          zstd
              ? [served.sublist(0, 1), served.sublist(1, 4), served.sublist(4)]
              : [
                  Uint8List(ContentChunk.minimum),
                  <int>[],
                  [7],
                ],
        ),
        200,
        contentLength: size,
      );
    });
    await verifyRemoteAssets(framed, feed, client);
    expect(calls, [
      (installer, null),
      (installer, 'bytes=0-0'),
      ('$installer.zst', null),
      ('$installer.zst', 'bytes=0-0'),
    ]);
    for (final index in [1, 4]) {
      served = [...sidecar]..[index] = 77;
      await expectLater(
        verifyRemoteAssets(framed, feed, client),
        throwsFormatException,
      );
      expect(calls.last, ('$installer.zst', null));
    }
  });

  test(
    'invalid feed or empty static inventory never opens a connection',
    () async {
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('', 404);
      });
      for (final url in [
        feed.replace(scheme: 'http'),
        feed.replace(userInfo: 'secret'),
        feed.replace(query: 'key=secret'),
        feed.replace(fragment: 'secret'),
        feed.replace(path: '/update.json/'),
        feed.replace(path: '/a%2Fb/update.json'),
      ]) {
        await expectLater(
          verifyRemoteAssets(plain, url, client),
          throwsFormatException,
        );
      }
      await expectLater(
        verifyRemoteAssets(sparkle, feed, client),
        throwsFormatException,
      );
      expect(requests, 0);
    },
  );

  test(
    'rejects missing, redirected, encoded, or corrupt full assets',
    () async {
      for (final response in [
        http.Response('secret', 404),
        http.Response(
          '',
          302,
          headers: {'location': 'https://other.test/secret'},
        ),
        http.Response.bytes(
          payload,
          200,
          request: http.Request('GET', Uri.https('other.test', '/secret')),
        ),
        http.Response.bytes(
          payload,
          200,
          headers: {'content-encoding': 'gzip'},
        ),
        http.Response.bytes(
          payload,
          200,
          headers: {'content-range': 'bytes 0-2/3'},
        ),
        http.Response.bytes(payload, 200, headers: {'content-length': '4'}),
        http.Response.bytes([10, 20, 31], 200),
      ]) {
        var requests = 0;
        final client = MockClient((_) async {
          requests++;
          return response;
        });
        await expectLater(
          verifyRemoteAssets(plain, feed, client),
          throwsFormatException,
        );
        expect(requests, 1);
      }
    },
  );

  test(
    'requires exact declared and streamed lengths and cancels oversized bodies',
    () async {
      for (final (length, body) in <(int?, List<int>)>[
        (null, payload),
        (2, payload),
        (3, [10, 20]),
        (3, [...payload, 40]),
      ]) {
        var cancelled = false;
        final controller = StreamController<List<int>>(
          onCancel: () => cancelled = true,
        );
        final client = MockClient.streaming((_, _) async {
          controller.add(body);
          if (body.length < payload.length) unawaited(controller.close());
          return http.StreamedResponse(
            controller.stream,
            200,
            contentLength: length,
          );
        });
        await expectLater(
          verifyRemoteAssets(plain, feed, client),
          throwsFormatException,
        );
        expect(cancelled, isTrue);
        await controller.close();
      }
    },
  );

  test(
    'requires HTTP 206 with the exact first byte and signed total',
    () async {
      for (final response in [
        http.Response.bytes(payload, 200),
        http.Response.bytes([10], 206),
        http.Response.bytes(
          [10],
          206,
          headers: {'content-range': 'bytes 0-0/4'},
        ),
        http.Response.bytes(
          [10, 20],
          206,
          headers: {'content-range': 'bytes 0-0/3'},
        ),
        http.Response.bytes(
          [9],
          206,
          headers: {'content-range': 'bytes 0-0/3'},
        ),
      ]) {
        final client = MockClient(
          (request) async => request.headers.containsKey('range')
              ? response
              : http.Response.bytes(payload, 200),
        );
        await expectLater(
          verifyRemoteAssets(plain, feed, client),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'transport errors never expose response contents or feed URLs',
    () async {
      final client = MockClient(
        (_) async => throw http.ClientException('secret', feed),
      );
      await expectLater(
        verifyRemoteAssets(plain, feed, client),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'diagnostic',
            allOf(
              contains(installer),
              isNot(contains('secret')),
              isNot(contains(feed.host)),
            ),
          ),
        ),
      );
    },
  );

  test('idle transfer aborts even with an uncooperative client', () async {
    var cancelled = false;
    final body = StreamController<List<int>>(onCancel: () => cancelled = true);
    final client = MockClient.streaming(
      (_, _) async => http.StreamedResponse(
        body.stream,
        200,
        contentLength: payload.length,
      ),
    );
    // Expire idle timers on the next event, after the mock's immediate headers.
    final result = runZoned(
      () => verifyRemoteAssets(plain, feed, client),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, delay, callback) =>
            parent.createTimer(
              zone,
              delay == const Duration(seconds: 30) ? Duration.zero : delay,
              callback,
            ),
      ),
    );
    await expectLater(result, throwsFormatException);
    expect(cancelled, isTrue);
    await body.close();
  });
}
