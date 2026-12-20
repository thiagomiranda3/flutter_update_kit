// CI-only publisher rehearsal on a private HTTPS origin. Keep publication
// traffic separate from the client measurements in appimage_handoff.dart.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:flutter_update_kit/src/remote_publication.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'https_fixture.dart';

void _expect(bool ok, String message) {
  if (!ok) throw StateError(message);
}

Future<void> _mustReject(Future<void> Function() action) async {
  try {
    await action();
  } on FormatException {
    return;
  }
  throw StateError('Accepted an incomplete publication');
}

final class StagedFeed {
  final Directory site;
  final SimplePublicKey key;
  final HttpsFixture host;
  Publication? _live;
  String? _etag;

  StagedFeed._(this.site, this.key, this.host);

  static Future<StagedFeed> start(Directory root, SimplePublicKey key) async {
    final site = await root.createTemp('https-');
    return StagedFeed._(site, key, await HttpsFixture.start(site));
  }

  Future<void> _unchanged(http.Client client) async {
    final response = await client.get(
      host.feed,
      headers: {'If-None-Match': _etag!},
    );
    _expect(
      response.statusCode == 304 &&
          response.bodyBytes.isEmpty &&
          response.headers['etag'] == _etag,
      'Feed changed before promotion',
    );
  }

  Future<void> publish(Publication source, {bool interrupt = false}) async {
    final client = host.client();
    try {
      final previous = _live;
      if (interrupt) {
        if (previous == null) throw StateError('Expected an active feed');
        // Stop a transfer mid-file, leaving only a hidden partial copy,
        // exactly as after a publisher exit before the final asset rename.
        final item = source.release.installer!;
        final upload = await site.createTemp('.upload-');
        final partial = File(p.join(upload.path, item.name));
        await File(p.join(source.manifest.parent.path, item.name))
            .openRead(0, item.size ~/ 2)
            .pipe(partial.openWrite());
        _expect(
          await partial.length() == item.size ~/ 2,
          'Missing partial upload',
        );
        await _mustReject(() => verifyRemoteAssets(source, host.feed, client));
        await _mustReject(() => source.publishDirectory(site, promote: true));
        await _unchanged(client);
        await verifyRemoteAssets(previous, host.feed, client);
        // Resume from the signed export alone in a fresh publisher directory.
        final retry = await site.parent.createTemp('retry-');
        await source.exportTo(retry);
        source = await Publication.open(
          File(p.join(retry.path, 'update.json')),
          key,
        );
      }
      await source.publishDirectory(site, promote: false);
      await verifyRemoteAssets(source, host.feed, client);
      final asset = host.feed.resolve(source.release.installer!.name);
      final head = await client.head(asset);
      _expect(
        head.statusCode == 200 &&
            head.headers['cache-control']!.contains('immutable') &&
            head.headers['content-length'] ==
                source.release.installer!.size.toString(),
        'Expected immutable installer caching',
      );
      if (previous != null) {
        await _unchanged(client);
      } else {
        _expect(
          (await client.get(host.feed)).statusCode == 404,
          'Premature feed',
        );
      }
      await source.publishDirectory(site, promote: true);
      final response = await client.get(
        host.feed,
        headers: {'If-None-Match': ?_etag},
      );
      final tag = response.headers['etag'];
      _expect(
        response.statusCode == 200 &&
            tag != null &&
            tag != _etag &&
            response.headers['cache-control'] == 'no-cache' &&
            utf8.decode(response.bodyBytes) == source.envelope,
        'Stale or unverified feed after promotion',
      );
      _etag = tag;
      _live = source;
      await _unchanged(client);
      if (previous != null) {
        await verifyRemoteAssets(previous, host.feed, client);
      }
    } finally {
      client.close();
    }
  }
}
