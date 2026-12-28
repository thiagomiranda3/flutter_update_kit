import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/object_publication.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void main() {
  for (final provider in objectProviders) {
    test(
      '$provider retries an immutable upload, authenticates bytes and commits last',
      () async {
        final dir = await Directory.systemTemp.createTemp('object-');
        addTearDown(() => dir.delete(recursive: true));
        final signer = await Ed25519().newKeyPair();
        final feed = Uri.parse('https://storage.invalid/releases/update.json');
        final files = <String, List<int>>{};
        final grants = <String, String>{};
        Map<String, String>? reads;
        var calls = 0, error = 429;
        var raced = false;
        var readFailure = 0;
        var writes = 0;
        var badHeaders = <String, String>{};
        final client = MockClient((request) async {
          calls++;
          final name = request.url.pathSegments.last;
          expect(request.url.origin, feed.origin);
          expect(request.followRedirects, isFalse);
          final existing = files[name];
          if (request.method == 'GET') {
            expect(request.url.query, reads == null ? '' : 'read=temporary');
            if (name == 'v2.AppImage' && readFailure != 0) {
              return http.Response('secret', readFailure);
            }
            if (existing == null) return http.Response('', 404);
            if (request.headers['range'] != null) {
              return http.Response.bytes(
                [existing.first],
                206,
                headers: {'content-range': 'bytes 0-0/${existing.length}'},
              );
            }
            return http.Response.bytes(
              existing,
              200,
              headers: {
                'etag': '"test"',
                if (name == 'update.json') ...badHeaders,
              },
            );
          }
          writes++;
          expect(request.method, 'PUT');
          if (reads != null) {
            expect(request.headers['cache-control'], 'private, no-store');
          }
          expect(request.url.toString(), grants[name]);
          expect(
            request.headers['x-ms-blob-type'],
            provider == 'azure' ? 'BlockBlob' : isNull,
          );
          if (error != 0) return http.Response('secret', error);
          if (existing != null && name == 'update.json') {
            expect(request.headers['if-match'], '"test"');
            if (raced) return http.Response('', 412);
          } else {
            expect(request.headers['if-none-match'], '*');
            if (existing != null) return http.Response('', 412);
          }
          files[name] = request.bodyBytes;
          return http.Response('', 201);
        });
        addTearDown(client.close);
        late Publication pub;
        Future<void> prepare(int n) async {
          final name = 'v$n.AppImage';
          final file = await File(p.join(dir.path, name))
              .writeAsString('payload $n');
          final release = Release(
            app: 'demo',
            target: 'linux-x64',
            channel: 'stable',
            version: '$n.0.0',
            sequence: n,
            installer: await Artifact.fromFile(file),
          );
          final manifest = await File(p.join(dir.path, 'update.json'))
              .writeAsString(await release.sign(signer));
          pub = await Publication.open(
            manifest,
            await signer.extractPublicKey(),
          );
          for (final item in ['update.json', name]) {
            grants[item] = feed.resolve('$item?temporary=secret').toString();
          }
        }

        Future<void> publish({bool promote = false, bool preview = false}) =>
            publishObjects(
              pub,
              feed,
              provider,
              client,
              promote: promote,
              preview: preview,
              grants: grants,
              getGrants: reads,
            );
        await prepare(1);
        await publish(preview: true);
        expect(calls, 0);
        final grant = grants['v1.AppImage']!;
        for (final invalid in [
          grant.replaceFirst('storage.invalid', 'another.invalid'),
          grant.replaceFirst('releases/', 'releases/old/../'),
          grant.replaceFirst('https://', 'https://user@'),
          grant.split('?').first,
          '$grant#private',
          '$grant${'x' * 16384}',
          '$grant\n',
        ]) {
          grants['v1.AppImage'] = invalid;
          await expectLater(
            publish(),
            throwsA(
              isA<FormatException>().having(
                (e) => e.toString(),
                'redacted',
                isNot(contains('secret')),
              ),
            ),
          );
          expect(calls, 0);
        }
        grants['v1.AppImage'] = grant;
        for (final code in [401, 403, 429, 302, 503]) {
          error = code;
          await expectLater(publish(), throwsFormatException);
        }
        error = 0;
        await publish();
        await publish();
        expect(files.containsKey('update.json'), isFalse);
        await publish(promote: true);
        final live = files['update.json'];
        await prepare(2);
        final before = calls;
        reads = {'update.json': '$feed?read=temporary'};
        await expectLater(publish(), throwsFormatException);
        reads['v2.AppImage'] = 'https://other.invalid/v2.AppImage?wrong=secret';
        await expectLater(publish(promote: true), throwsFormatException);
        expect(calls, before);
        reads['v2.AppImage'] = feed
            .resolve('v2.AppImage?read=temporary')
            .toString();
        await expectLater(publish(promote: true), throwsFormatException);
        final beforeWrites = writes;
        for (final code in [302, 403, 500]) {
          readFailure = code;
          await expectLater(publish(), throwsFormatException);
          expect(writes, beforeWrites);
        }
        readFailure = 0;
        files['v2.AppImage'] = [1, 2];
        await expectLater(publish(), throwsFormatException);
        expect(files['update.json'], live);
        files.remove('v2.AppImage');
        await publish();
        await publish();
        expect(writes, beforeWrites + 1);
        for (final headers in [
          {'content-encoding': 'gzip'},
          {'content-range': 'bytes 0-1/10'},
          {'etag': 'W/"test"'},
        ]) {
          badHeaders = headers;
          await expectLater(publish(promote: true), throwsFormatException);
          expect(files['update.json'], live);
        }
        badHeaders = {};
        raced = true;
        await expectLater(publish(promote: true), throwsFormatException);
        expect(files['update.json'], live);
        raced = false;
        await publish(promote: true);
        expect(files['update.json'], isNot(live));
        reads = null;
        await prepare(1);
        await expectLater(publish(promote: true), throwsFormatException);
        expect(files['v1.AppImage'], isNotNull);
      },
    );
  }
}
