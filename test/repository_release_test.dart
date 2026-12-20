import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/repository_release.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final gitlab in [true, false]) {
    final feed = Uri.https('public.invalid', '/channel/update.json');
    final endpoint = Uri.https(
      'api.invalid',
      gitlab
          ? '/api/v4/projects/3/releases'
          : '/api/v1/repos/example/demo/releases',
    );
    final provider = gitlab ? 'gitlab' : 'gitea';
    Map release(String tag, String url) {
      final links = [
        {'name': 'update.json', gitlab ? 'url' : 'browser_download_url': url},
      ];
      return {
        'tag_name': tag,
        'draft': false,
        'prerelease': false,
        'assets': gitlab ? {'links': links} : links,
      };
    }

    test(
      '$provider rejects malformed API scopes before sending credentials',
      () async {
        var calls = 0;
        final client = MockClient((request) async {
          calls++;
          return http.Response('[]', 200);
        });
        addTearDown(client.close);
        for (final url in [
          endpoint.replace(scheme: 'http'),
          endpoint.replace(userInfo: 'secret'),
          endpoint.replace(query: 'key=secret'),
          endpoint.replace(path: '/unrelated'),
        ]) {
          await expectLater(
            repositoryRelease(
              client,
              url,
              feed,
              'stable',
              gitlab: gitlab,
              token: 'secret',
            ),
            throwsFormatException,
          );
        }
        await expectLater(
          repositoryRelease(
            client,
            endpoint,
            feed.replace(query: 'key=secret'),
            'stable',
            gitlab: gitlab,
            token: 'secret',
          ),
          throwsFormatException,
        );
        expect(calls, 0);
      },
    );

    test(
      '$provider rejects partial metadata and duplicate candidate tags',
      () async {
        final manifest = feed.toString();
        final data = [release('v1.0.0', manifest)];
        var headers = <String, String>{};
        final client = MockClient((request) async {
          expect(request.headers['Accept-Encoding'], 'identity');
          return http.Response(jsonEncode(data), 200, headers: headers);
        });
        addTearDown(client.close);
        Future<RepositoryRelease?> lookup() =>
            repositoryRelease(client, endpoint, feed, 'stable', gitlab: gitlab);
        expect((await lookup())!.version, '1.0.0');
        for (final invalid in [
          {'content-range': 'bytes 0-1/2'},
          {'content-encoding': 'gzip'},
        ]) {
          headers = invalid;
          await expectLater(lookup(), throwsFormatException);
        }
        headers = {};
        data.add(release('1.0.0', manifest));
        await expectLater(lookup(), throwsFormatException);
        data.clear();
        for (final url in [
          'https:/broken/update.json',
          'https://other.invalid/update.json',
          'https://private@public.invalid/update.json',
          '$manifest?private=key',
          '$manifest#fragment',
          'https://public.invalid/file.AppImage',
        ]) {
          data
            ..clear()
            ..add(release('1.1.0', url));
          expect(await lookup(), isNull);
        }
      },
    );
  }
}
