// Loopback only. Exercise TLS and real HTTP framing, including empty replies.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;

import '../tool/https_fixture.dart';

void main() {
  if (!Platform.isLinux && !Platform.isMacOS) {
    test('HTTPS fixture', () {}, skip: 'Requires Linux or macOS and OpenSSL');
    return;
  }
  late Directory root;
  late HttpsFixture host;
  late http.Client client;
  late Uri asset;
  File file(String name) => File(p.join(root.path, name));
  const name = 'v2.0.0+2-demo.AppImage';
  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('kit-site-');
    addTearDown(() => temp.delete(recursive: true));
    root = await temp.createTemp('public-');
    await file(name).writeAsString('abcdef');
    host = await HttpsFixture.start(root);
    addTearDown(host.close);
    client = host.client();
    addTearDown(client.close);
    asset = host.feed.resolve(name);
  });

  test('only the scoped client trusts this origin', () async {
    expect(host.feed.scheme, 'https');
    expect(host.feed.host, '127.0.0.1');
    expect(host.feed.path, '/update.json');
    final untrusted = IOClient(HttpClient()..findProxy = (_) => 'DIRECT');
    addTearDown(untrusted.close);
    await expectLater(untrusted.get(asset), throwsA(isA<HandshakeException>()));
    final other = await HttpsFixture.start(root);
    addTearDown(other.close);
    final attempts = <(String, bool)>[];
    final audited = host.client(
      onAttempt: (destination, allowed) => attempts.add((destination, allowed)),
    );
    addTearDown(audited.close);
    for (final uri in [
      other.feed,
      host.feed.replace(scheme: 'http'),
      host.feed.replace(userInfo: 'foreign'),
    ]) {
      await expectLater(audited.get(uri), throwsA(isA<http.ClientException>()));
    }
    expect(other.requests, 0);
    expect(host.requests, 0);
    expect((await audited.read(asset)), 'abcdef');
    expect(attempts, [
      for (var i = 0; i < 3; i++) ('blocked', false),
      (host.feed.origin, true),
    ]);
  });

  test('atomic promotion invalidates a same-size feed ETag', () async {
    expect((await client.get(host.feed)).statusCode, 404);
    await file('update.json').writeAsString('{"v":1}');
    final first = await client.get(host.feed);
    expect(first.body, '{"v":1}');
    expect(first.headers['cache-control'], 'no-cache');
    final tag = first.headers['etag']!;
    final headers = {'If-None-Match': tag};
    final hit = await client.get(host.feed, headers: headers);
    expect(hit.statusCode, 304);
    expect(hit.headers['etag'], tag);
    expect(hit.bodyBytes, isEmpty);
    final next = await file('.pending').writeAsString('{"v":2}');
    await next.rename(file('update.json').path);
    final changed = await client.get(host.feed, headers: headers);
    expect(changed.statusCode, 200);
    expect(changed.headers['etag'], isNot(tag));
    expect(changed.body, '{"v":2}');
    expect(host.bytesServed, 14);
    expect(host.requests, 4);
  });

  test('HEAD reports full size and only strong If-Range resumes', () async {
    final head = await client.head(asset);
    expect(head.statusCode, 200);
    expect(head.headers['content-length'], '6');
    expect(head.headers['accept-ranges'], 'bytes');
    expect(head.headers['cache-control'], contains('immutable'));
    expect(head.bodyBytes, isEmpty);
    expect(host.bytesServed, 0);
    final tag = head.headers['etag']!;
    final resume = await client.get(
      asset,
      headers: {'Range': 'bytes=2-4', 'If-Range': tag},
    );
    expect(resume.statusCode, 206);
    expect(resume.headers['content-range'], 'bytes 2-4/6');
    expect(resume.headers['content-length'], '3');
    expect(resume.body, 'cde');
    for (final invalid in ['"stale"', 'W/$tag']) {
      final full = await client.get(
        asset,
        headers: {'Range': 'bytes=2-4', 'If-Range': invalid},
      );
      expect(full.statusCode, 200);
      expect(full.headers, isNot(contains('content-range')));
      expect(full.body, 'abcdef');
    }
    expect(host.bytesServed, 15);
    expect(host.rangeRequests, 1);
  });

  test('parallel ranges support open, suffix and truncated ends', () async {
    final ranges = await Future.wait([
      for (final range in ['0-0', '4-', '-3', '5-9'])
        client.get(asset, headers: {'Range': 'bytes=$range'}),
    ]);
    expect(ranges.map((r) => r.statusCode), everyElement(206));
    expect(ranges.map((r) => r.body), ['a', 'ef', 'def', 'f']);
    expect(host.bytesServed, 7);
    expect(host.rangeRequests, 4);
    expect(host.requests, 4);
  });

  test('malformed or unsatisfiable ranges have no response body', () async {
    for (final range in [
      'bytes=6-',
      'bytes=-0',
      'bytes=3-1',
      'bytes=-',
      'bytes=0-1,3-4',
      'bytes=0-9223372036854775808',
      'other=0-1',
    ]) {
      final invalid = await client.get(asset, headers: {'Range': range});
      expect(invalid.statusCode, 416, reason: range);
      expect(invalid.headers['content-range'], 'bytes */6');
      expect(invalid.bodyBytes, isEmpty);
    }
    expect(host.bytesServed, 0);
    expect(host.rangeRequests, 0);
  });

  test('only direct regular release files can be read', () async {
    final private = await File(p.join(root.parent.path, 'key'))
        .writeAsString('secret');
    await Link(file('link').path).create(private.path);
    await file('.update-kit.lock').writeAsString('secret');
    await Directory(file('nested').path).create();
    await file('nested/partial').writeAsString('secret');
    for (final path in [
      'link',
      '.update-kit.lock',
      'nested',
      'nested/partial',
      'nested%2Fpartial',
      '..%2Fkey',
      '%FF',
      '$name?secret=1',
    ]) {
      final response = await client.get(host.feed.resolve(path));
      expect(response.statusCode, 404, reason: path);
      expect(response.bodyBytes, isEmpty);
    }
    final rejected = await client.post(asset, body: 'changed');
    expect(rejected.statusCode, 405);
    expect(rejected.headers['allow'], 'GET, HEAD');
    expect(await file(name).readAsString(), 'abcdef');
    expect(host.bytesServed, 0);
  });
}
