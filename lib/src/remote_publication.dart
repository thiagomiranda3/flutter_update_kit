// Publisher-only verification of staged static assets. The optional live
// check also reads the promoted feed. Neither mode writes to the origin.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../flutter_update_kit.dart';
import 'github_releases.dart';
import 'publication.dart';
import 'response_body.dart';

/// Verify the signed bytes at [feed]'s origin before promoting a release.
/// The caller owns [client]. For private hosting supply one temporary GET
/// URL per exact object in [getGrants], valid with and without Range.
Future<void> verifyRemoteAssets(
  Publication source,
  Uri feed,
  http.Client client, {
  bool live = false,
  Map<String, String>? getGrants,
}) async {
  checkPublicationFeed(feed);
  final release = source.release;
  final assets = [release.installer, release.module, release.aot].nonNulls;
  if (assets.isEmpty) {
    throw const FormatException('No signed static assets to check');
  }
  final targets = <String, Uri>{};
  for (final name in [
    if (live) 'update.json',
    for (final asset in assets) ...[
      asset.name,
      if (asset.hasZstd) '${asset.name}.zst',
    ],
  ]) {
    final object = feed.resolve(name);
    targets[name] = getGrants == null
        ? object
        : temporaryObjectUrl(object, getGrants[name], 'GET');
  }
  if (live) {
    final bytes = utf8.encode(source.envelope);
    var index = 0;
    try {
      await _read(client, targets['update.json']!, bytes.length, (part) {
        for (final value in part) {
          if (value != bytes[index++]) throw const FormatException();
        }
      });
    } on Object {
      throw const FormatException(
        'Check promotion and revalidate cached update.json against the signed release',
      );
    }
  }
  for (final asset in assets) {
    await _verify(client, targets[asset.name]!, [
      (asset.size, asset.digest),
    ], probe: asset == release.installer);
    if (asset.hasZstd) {
      await _verify(client, targets['${asset.name}.zst']!, [
        for (final chunk in asset.chunks)
          (chunk.frameSize!, chunk.frameDigest!),
      ], probe: true);
    }
  }
}

// Each full payload has one signed digest. A sidecar has one digest per
// compressed frame. Stream across arbitrary HTTP chunk boundaries in both cases.
Future<void> _verify(
  http.Client client,
  Uri uri,
  List<(int, String)> parts, {
  required bool probe,
}) async {
  final size = parts.fold<int>(0, (total, part) => total + part.$1);
  final name = uri.pathSegments.last;
  var index = 0, remaining = parts.first.$1;
  ByteConversionSink? hash;
  int? first;
  try {
    await _read(client, uri, size, (bytes) {
      if (bytes.isEmpty) return;
      first ??= bytes.first;
      var offset = 0;
      while (offset < bytes.length) {
        hash ??= sha256.startChunkedConversion(
          ChunkedConversionSink<Digest>.withCallback((values) {
            if (values.single.toString() != parts[index].$2) {
              throw const FormatException();
            }
          }),
        );
        final count = min(bytes.length - offset, remaining);
        remaining -= count;
        hash!.addSlice(bytes, offset, offset + count, remaining == 0);
        offset += count;
        if (remaining == 0) {
          hash = null;
          index++;
          if (index < parts.length) remaining = parts[index].$1;
        }
      }
    });
  } on Object {
    // Network errors can include the URL, headers or response contents.
    throw FormatException(
      'Serve the signed $name directly with its exact length and digest',
    );
  }
  if (probe) {
    try {
      await _read(client, uri, size, (bytes) {
        if (bytes.isNotEmpty && bytes.first != first) {
          throw const FormatException();
        }
      }, range: true);
    } on Object {
      throw FormatException(
        'Serve matching HTTP 206 byte ranges for $name. The full file passed verification, but differential transfer is unavailable.',
      );
    }
  }
}

Future<void> _read(
  http.Client client,
  Uri uri,
  int size,
  void Function(List<int>) consume, {
  bool range = false,
}) async {
  const idle = Duration(seconds: 30);
  final abort = Completer<void>();
  final request = http.AbortableRequest('GET', uri, abortTrigger: abort.future)
    ..followRedirects = false
    ..headers['Accept-Encoding'] = 'identity';
  if (range) request.headers['Range'] = 'bytes=0-0';
  final timer = Timer(
    range ? idle : const Duration(minutes: 15),
    () => abort.complete(),
  );
  try {
    final response = await client.send(request).timeout(idle);
    final headers = response.headers;
    final expected = range ? 1 : size;
    final resolved = switch (response) {
      http.BaseResponseWithUrl(:final url) => url,
      _ => uri,
    };
    if (response.isRedirect ||
        resolved != uri ||
        (response.request != null && response.request!.url != uri) ||
        response.statusCode != (range ? 206 : 200) ||
        response.contentLength != expected ||
        (headers.containsKey('content-length') &&
            headers['content-length'] != '$expected') ||
        headers['content-range'] != (range ? 'bytes 0-0/$size' : null) ||
        (headers['content-encoding'] ?? 'identity') != 'identity') {
      discardBody(response);
      throw const FormatException();
    }
    var received = 0;
    await consumeBody(response.stream, uri, abort, (bytes) {
      received += bytes.length;
      if (received > expected) throw const FormatException();
      consume(bytes);
    }, idleTimeout: idle);
    if (received != expected) throw const FormatException();
  } finally {
    timer.cancel();
    if (!abort.isCompleted) abort.complete();
  }
}

/// Reject ambiguous or credential-bearing feed addresses before any I/O.
void checkPublicationFeed(Uri feed) {
  if (feed.scheme != 'https' ||
      feed.host.isEmpty ||
      feed.userInfo.isNotEmpty ||
      feed.hasQuery ||
      feed.hasFragment ||
      feed.pathSegments.isEmpty ||
      feed.pathSegments.last != 'update.json' ||
      feed.pathSegments.any((s) => !releaseFilename.hasMatch(s))) {
    throw const FormatException('Expected a direct HTTPS update.json URL');
  }
}

/// Bind a temporary grant to the exact public object before starting I/O.
/// Reject aliases that URI normalization might otherwise silently accept.
Uri temporaryObjectUrl(Uri object, String? grant, String method) {
  final raw = grant ?? '';
  final signed =
      raw.length <= 16384 &&
          raw.startsWith('$object?') &&
          !RegExp(r'[^!-~]').hasMatch(raw)
      ? Uri.tryParse(raw)
      : null;
  if (signed == null ||
      signed.userInfo.isNotEmpty ||
      signed.hasFragment ||
      signed.query.isEmpty ||
      signed.scheme != 'https' ||
      signed.host.isEmpty ||
      signed.origin != object.origin ||
      signed.path != object.path) {
    throw FormatException(
      'Supply a temporary $method URL for each exact object',
    );
  }
  return signed;
}
