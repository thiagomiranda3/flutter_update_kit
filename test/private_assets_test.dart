// Exercise temporary bucket URLs without credentials or external services.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late Directory root;
  late SimpleKeyPair key;
  late String public;
  final feeds = [
    BucketFeed.r2Api(
      accountId: 'a' * 32,
      bucket: 'my-releases',
      object: 'stable/updates.json',
    ),
    BucketFeed.s3(
      bucket: 'my-releases',
      region: 'us-west-2',
      object: 'stable/updates.json',
    ),
  ];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('kit-private-');
    addTearDown(() => root.delete(recursive: true));
    key = await Ed25519().newKeyPair();
    public = base64Encode((await key.extractPublicKey()).bytes);
  });

  UpdateKit host(
    Uri feed,
    Future<Uri> Function(Uri, Map<String, String>)? signer, {
    http.Client? client,
    List<Uri> mirrors = const [],
    Future<String> Function()? accessToken,
  }) {
    final kit = UpdateKit(
      app: 'demo',
      channel: 'stable',
      target: 'linux-x64',
      current: '1.0.0',
      abi: 'A',
      feed: feed,
      storage: root,
      publicKey: public,
      cohort: 0,
      retries: 0,
      presign: signer,
      accessToken: accessToken,
      mirrors: mirrors,
      client: client ?? MockClient((_) async => fail('Unexpected request')),
    );
    addTearDown(kit.dispose);
    return kit;
  }

  for (final feed in feeds) {
    test(
      'fresh scoped GET for manifest, transfer and resume on ${feed.host}',
      () async {
        final file = await File('${root.path}/a+b.evc').writeAsString('hello');
        final wire = await Release(
          app: 'demo',
          channel: 'stable',
          target: 'linux-x64',
          version: '1.1.0',
          abi: 'A',
          module: await Artifact.fromFile(file),
        ).sign(key);
        final objects = <Uri>[];
        final headers = <Map<String, String>>[];
        final kit = host(
          feed,
          (object, requestHeaders) async {
            objects.add(object);
            headers.add(requestHeaders);
            expect(() => requestHeaders.clear(), throwsUnsupportedError);
            return Uri.parse(object.toString().replaceAll('+', '%2B'))
                .replace(query: 'signature=temporary-${objects.length}');
          },
          client: MockClient((r) async {
            expect(r.method, 'GET');
            expect(r.followRedirects, isFalse);
            expect(r.headers.containsKey('authorization'), isFalse);
            expect(r.url.query, 'signature=temporary-${objects.length}');
            if (r.url.path.endsWith('.json')) return http.Response(wire, 200);
            expect(r.url.pathSegments.last, 'a+b.evc');
            if (objects.length == 2) {
              return http.Response('he', 200, headers: {'etag': '"v1"'});
            }
            expect(r.headers['range'], 'bytes=2-4');
            expect(r.headers['if-range'], '"v1"');
            return http.Response(
              'llo',
              206,
              headers: {'etag': '"v1"', 'content-range': 'bytes 2-4/5'},
            );
          }),
        );
        final offer = (await kit.check())!;
        await expectLater(
          kit.download(offer),
          throwsA(isA<http.ClientException>()),
        );
        // An unrelated skip writes the journal between transfer attempts.
        await kit.skip('2.0.0');
        await kit.download(offer);
        expect((await kit.boot(utf8.decode))!.value, 'hello');
        final asset = feed.resolve('a+b.evc');
        expect(objects, [feed, asset, asset]);
        expect(headers, [
          {},
          {},
          {'Range': 'bytes=2-4', 'If-Range': '"v1"'},
        ]);
        await for (final entry in root.list(recursive: true)) {
          if (entry is File) {
            expect(await entry.readAsString(), isNot(contains('temporary-')));
          }
        }
      },
    );
  }

  test(
    'refuse ambiguous credentials or a different object before transport',
    () async {
      final feed = feeds.first;
      Future<Uri> identity(Uri input, Map<String, String> _) async => input;
      expect(
        () => host(feed, identity, mirrors: [Uri.https('mirror.invalid', '/')]),
        throwsFormatException,
      );
      expect(
        () => host(feed, identity, accessToken: () async => 'token'),
        throwsFormatException,
      );
      final signed = feed.replace(query: 'sig=temporary');
      for (final invalid in [
        feed,
        signed.replace(host: 'other.invalid'),
        signed.replace(userInfo: 'user'),
        signed.replace(port: 444),
        signed.replace(path: '/other.json'),
        signed.replace(fragment: 'fragment'),
        signed.replace(scheme: 'http'),
      ]) {
        final kit = host(feed, (_, _) async => invalid);
        await expectLater(kit.check(), throwsFormatException);
      }
    },
  );

  test('reject redirects and omit gateway secrets from events', () async {
    final feed = feeds.first;
    final signed = feed.replace(query: 'sig=secret');
    final kit = host(
      feed,
      (_, _) async => signed,
      client: MockClient((r) async {
        expect(r.followRedirects, isFalse);
        return http.Response(
          '',
          302,
          headers: {'location': 'https://other.invalid/'},
        );
      }),
    );
    await expectLater(kit.check(), throwsA(isA<HttpException>()));
    expect(kit.lastEvent!.error.toString(), isNot(contains('secret')));
    final failed = host(
      feed,
      (_, _) async => throw http.ClientException('secret', signed),
    );
    await expectLater(failed.check(), throwsA(isA<http.ClientException>()));
    expect(failed.lastEvent!.error.toString(), isNot(contains('secret')));
    final invalid = host(feed, (_, _) async => throw StateError('secret'));
    await expectLater(invalid.check(), throwsA(isA<HttpException>()));
    expect(invalid.lastEvent!.error.toString(), isNot(contains('secret')));
  });

  for (final failure in ['callback', 'invalid', 'headers', 'body', 'timeout']) {
    test('bearer errors are redacted during $failure', () async {
      const secret = 'private-token';
      final seen = <String?>[];
      final kit = host(
        feeds.first,
        null,
        accessToken: () async => switch (failure) {
          'callback' => throw StateError(secret),
          'timeout' => throw TimeoutException(secret),
          'invalid' => '$secret\x00',
          _ => secret,
        },
        client: MockClient.streaming((request, _) async {
          final header = request.headers['authorization'];
          seen.add(header);
          if (failure == 'headers') throw ArgumentError(header);
          return http.StreamedResponse(
            Stream.error(http.ClientException('failed: $header')),
            200,
          );
        }),
      );
      final category = switch (failure) {
        'body' => isA<http.ClientException>(),
        'invalid' => isA<FormatException>(),
        'timeout' => isA<TimeoutException>(),
        _ => isA<HttpException>(),
      };
      await expectLater(
        kit.check(),
        throwsA(
          allOf(
            category,
            predicate<Object>((e) => !e.toString().contains(secret)),
          ),
        ),
      );
      expect(
        seen,
        failure == 'headers' || failure == 'body'
            ? ['Bearer $secret']
            : isEmpty,
      );
      expect(kit.lastEvent!.error.toString(), isNot(contains(secret)));
    });
  }

  test('cancellation wins while the gateway is issuing its URL', () async {
    final started = Completer<void>();
    final signer = Completer<Uri>();
    final kit = host(feeds.first, (_, _) {
      started.complete();
      return signer.future;
    });
    final check = expectLater(
      kit.check(),
      throwsA(isA<http.RequestAbortedException>()),
    );
    await started.future;
    kit.cancel();
    await check.timeout(const Duration(seconds: 2));
    signer.complete(feeds.first.replace(query: 'sig=late'));
    await Future<void>.delayed(Duration.zero);
    expect(kit.lastEvent!.phase, Phase.cancelled);
  });
}
