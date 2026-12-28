// Publisher-owned, pre-authorized single-object writes. Public and private
// reads use the same canonical URLs. No bucket secrets are needed.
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
  Map<String, String>? getGrants,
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
      destinations[name] = temporaryObjectUrl(
        feed.resolve(name),
        grants[name],
        'PUT',
      );
    }
    // Validate every read-back grant before the first network request.
    // Staging also reads the current policy to prevent an accidental replay.
    final reads = getGrants == null ? null : Map<String, String>.of(getGrants);
    final urls = <String, Uri>{};
    if (reads != null) {
      for (final name in ['update.json', ...files.skip(1).map(p.basename)]) {
        final url = temporaryObjectUrl(feed.resolve(name), reads[name], 'GET');
        urls[name] = url;
      }
    }
    final previous = await _current(urls['update.json'] ?? feed, client);
    if (previous != null) {
      await source.validatePrevious(previous.text);
    }
    if (promote) {
      await verifyRemoteAssets(source, feed, client, getGrants: reads);
      if (previous?.text == source.envelope) return;
    }
    for (final name in names) {
      // A store can close the connection before a large, duplicate PUT
      // finishes. Skip existing private objects, then fully verify them
      // below. Still use conditional creation to handle a concurrent PUT.
      if (!promote && reads != null && await _present(urls[name]!, client)) {
        continue;
      }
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
            'Cache-Control': reads != null
                ? 'private, no-store'
                : promote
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
    await verifyRemoteAssets(
      source,
      feed,
      client,
      live: promote,
      getGrants: reads,
    );
  } finally {
    await scratch.delete(recursive: true);
  }
}

Future<bool> _present(Uri uri, http.Client client) async {
  final abort = Completer<void>();
  try {
    final request =
        http.AbortableRequest('GET', uri, abortTrigger: abort.future)
          ..followRedirects = false
          ..headers['Accept-Encoding'] = 'identity'
          ..headers['Range'] = 'bytes=0-0';
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 30));
    discardBody(response);
    if (!_direct(response, uri)) throw const FormatException();
    return switch (response.statusCode) {
      200 || 206 => true,
      404 => false,
      _ => throw const FormatException(),
    };
  } on Object {
    throw const FormatException(
      'Check private asset read access before staging.',
    );
  } finally {
    abort.complete();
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
