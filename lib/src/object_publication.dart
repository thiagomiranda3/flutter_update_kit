// Publisher-owned, pre-authorized single-object writes. Public reads use the
// exact client-facing URLs. No bucket secrets or list permission are needed.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../flutter_update_kit.dart';
import 'publication.dart';
import 'remote_publication.dart';
import 'response_body.dart';

/// Profiles require conditional creation and ETag-guarded replacement.
const objectProviders = {'s3', 'r2', 'minio', 'b2', 'azure'};

final class _Put extends http.BaseRequest with http.Abortable {
  final File file;
  @override
  final Future<void> abortTrigger;

  _Put(this.file, Uri url, this.abortTrigger) : super('PUT', url);

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(file.openRead());
  }
}

/// Stage only immutable files or explicitly switch the mutable feed after
/// read-back. Supply one temporary PUT URL per object, scoped to its GET
/// origin and path. Repeat the stage on a partial failure with fresh grants.
Future<void> publishObjects(
  Publication source,
  Uri feed,
  String provider,
  http.Client client, {
  required bool promote,
  required bool preview,
  required Map<String, String> grants,
}) async {
  if (!objectProviders.contains(provider)) {
    throw const FormatException('Unknown storage profile');
  }
  checkPublicationFeed(feed);
  final files = await source.verifyFiles();
  if (files.length == 1) throw const FormatException('No files to stage');
  if (preview) return;
  final scratch = await Directory.systemTemp.createTemp('kit-objects-');
  try {
    await source.exportTo(scratch);
    final names = promote
        ? ['update.json']
        : files.skip(1).map(p.basename).toList();
    final destinations = <String, Uri>{};
    for (final name in names) {
      final raw = grants[name] ?? '';
      // Require the literal public object URL before the query. URI
      // normalization otherwise turns aliases such as /old/../ into a match.
      final signed =
          raw.length <= 16384 &&
              raw.startsWith('${feed.resolve(name)}?') &&
              !RegExp(r'[^!-~]').hasMatch(raw)
          ? Uri.tryParse(raw)
          : null;
      if (signed == null ||
          signed.userInfo.isNotEmpty ||
          signed.hasFragment ||
          signed.query.isEmpty ||
          signed.scheme != 'https' ||
          signed.host.isEmpty ||
          signed.origin != feed.origin ||
          signed.path != feed.resolve(name).path) {
        throw const FormatException(
          'Supply a temporary PUT URL for each exact object',
        );
      }
      destinations[name] = signed;
    }
    final previous = await _current(feed, client);
    if (previous != null) {
      await source.validatePrevious(previous.text);
    }
    if (promote) {
      await verifyRemoteAssets(source, feed, client);
      if (previous?.text == source.envelope) return;
    }
    for (final name in names) {
      final file = File(p.join(scratch.path, name));
      final abort = Completer<void>();
      try {
        final request = _Put(file, destinations[name]!, abort.future)
          ..followRedirects = false
          ..contentLength = await file.length()
          ..headers.addAll({
            if (promote && previous != null)
              'If-Match': previous.etag
            else
              'If-None-Match': '*',
            if (provider == 'azure') 'x-ms-blob-type': 'BlockBlob',
            'Content-Type': promote
                ? 'application/json'
                : 'application/octet-stream',
            'Cache-Control': promote
                ? 'no-cache'
                : 'public, max-age=31536000, immutable',
          });
        final response = await client
            .send(request)
            .timeout(const Duration(minutes: 15));
        discardBody(response);
        // A previous attempt may have committed an immutable object. A
        // precondition failure is harmless only after full digest read-back.
        if (!_direct(response, request.url) ||
            (![200, 201, 204].contains(response.statusCode) &&
                (promote || response.statusCode != 412))) {
          throw const FormatException();
        }
      } on Object {
        throw const FormatException(
          'Conditional upload failed. Check the active feed and retry with fresh grants.',
        );
      } finally {
        abort.complete();
      }
    }
    await verifyRemoteAssets(source, feed, client, live: promote);
  } finally {
    await scratch.delete(recursive: true);
  }
}

bool _direct(http.StreamedResponse response, Uri requested) =>
    !response.isRedirect &&
    (response.request == null || response.request!.url == requested) &&
    switch (response) {
      http.BaseResponseWithUrl(:final url) => url == requested,
      _ => true,
    };

Future<({String text, String etag})?> _current(
  Uri feed,
  http.Client client,
) async {
  const timeout = Duration(seconds: 30);
  final abort = Completer<void>();
  final timer = Timer(timeout, abort.complete);
  try {
    final request =
        http.AbortableRequest('GET', feed, abortTrigger: abort.future)
          ..followRedirects = false
          ..headers.addAll({
            'Accept-Encoding': 'identity',
            'Cache-Control': 'no-cache',
          });
    final response = await client.send(request).timeout(timeout);
    final tag = response.headers['etag'] ?? '';
    if (!_direct(response, feed)) {
      discardBody(response);
      throw const FormatException();
    }
    if (response.statusCode != 200 ||
        (response.contentLength ?? 0) > Release.maxManifestBytes ||
        response.headers.containsKey('content-range') ||
        (response.headers['content-encoding'] ?? 'identity') != 'identity' ||
        !RegExp(r'^"[!#-~]{1,512}"$').hasMatch(tag)) {
      discardBody(response);
      if (response.statusCode == 404) return null;
      throw const FormatException();
    }
    final bytes = <int>[];
    await consumeBody(response.stream, feed, abort, (part) {
      if (bytes.length + part.length > Release.maxManifestBytes) {
        throw const FormatException();
      }
      bytes.addAll(part);
    }, idleTimeout: timeout);
    if (bytes.length != (response.contentLength ?? bytes.length)) {
      throw const FormatException();
    }
    return (text: utf8.decode(bytes), etag: tag);
  } on Object {
    throw const FormatException(
      'Serve the current signed feed with a strong ETag or a first-release 404',
    );
  } finally {
    timer.cancel();
    if (!abort.isCompleted) abort.complete();
  }
}
