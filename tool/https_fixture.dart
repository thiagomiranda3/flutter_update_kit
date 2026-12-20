// CI-only static host for a disposable publication directory. Only clients
// created here trust its temporary CA. No proxies, redirects or global trust.
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_update_kit/src/github_releases.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;

final class HttpsFixture {
  final Directory _root;
  final HttpServer _server;
  final SecurityContext _trust;
  final String? _requiredQuery;
  final Uri feed;
  // Optional loopback-only latency and status faults for transfer studies.
  final Future<int?> Function(HttpRequest)? _beforeResponse;
  final _tags = <(String, int, DateTime, DateTime), Future<String>>{};
  int _bytes = 0, _ranges = 0, _requests = 0;

  HttpsFixture._(
    this._root,
    this._server,
    this._trust,
    this._beforeResponse,
    this._requiredQuery,
  ) : feed = Uri.https('127.0.0.1:${_server.port}', '/update.json');

  int get bytesServed => _bytes;
  int get rangeRequests => _ranges;
  int get requests => _requests;

  static Future<HttpsFixture> start(
    Directory root, {
    Future<int?> Function(HttpRequest)? beforeResponse,
    String? requiredQuery,
  }) async {
    if (!Platform.isLinux && !Platform.isMacOS && !Platform.isWindows) {
      throw UnsupportedError('HTTPS fixture requires a desktop host');
    }
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FormatException('Expected a private publication directory');
    }
    final canonical = Directory(await root.resolveSymbolicLinks());
    final (identity, trust) = await _credentials();
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      identity,
    );
    final host = HttpsFixture._(
      canonical,
      server,
      trust,
      beforeResponse,
      requiredQuery,
    );
    server.listen(host._serve);
    return host;
  }

  /// The caller owns this client and must close it after use.
  http.Client client({
    void Function(String destination, bool allowed)? onAttempt,
  }) => _FixtureClient(feed.origin, _trust, onAttempt);

  Future<void> close() async {
    await _server.close(force: true);
  }

  Future<void> _serve(HttpRequest request) async {
    _requests++;
    final response = request.response;
    try {
      if (_beforeResponse case final before?) {
        final status = await before(request);
        if (status != null) {
          response.statusCode = status;
          return;
        }
      }
      await _respond(request, response);
    } on FileSystemException {
      // A staged file may disappear before it becomes visible.
      response.statusCode = HttpStatus.notFound;
    } on SocketException {
      // A downloader may cancel a range request.
    } finally {
      await response.close();
    }
  }

  Future<void> _respond(HttpRequest request, HttpResponse response) async {
    if (!const {'GET', 'HEAD'}.contains(request.method)) {
      response.statusCode = HttpStatus.methodNotAllowed;
      response.headers.set('Allow', 'GET, HEAD');
      return;
    }
    final uri = request.uri;
    // Release names are ASCII. Check the raw path to reject encoded separators
    // and invalid UTF-8 without decoding untrusted segments.
    final name = uri.path.startsWith('/') ? uri.path.substring(1) : '';
    final base = name.endsWith('.zst')
        ? name.substring(0, name.length - 4)
        : name;
    if (uri.hasAuthority ||
        (_requiredQuery == null ? uri.hasQuery : uri.query != _requiredQuery) ||
        uri.hasFragment ||
        !releaseFilename.hasMatch(base) ||
        base.endsWith('.')) {
      response.statusCode = HttpStatus.notFound;
      return;
    }
    final file = File(p.join(_root.path, name));
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.resolveSymbolicLinks() != file.path) {
      response.statusCode = HttpStatus.notFound;
      return;
    }
    // Snapshot the mutable feed so a concurrent atomic promotion cannot
    // change the bytes between computing an ETag and sending the response.
    final manifest = name == 'update.json' ? await file.readAsBytes() : null;
    final stat = await file.stat();
    final size = manifest?.length ?? stat.size;
    // Hash each immutable asset only once, including for parallel ranges.
    final hash = manifest != null
        ? sha256.convert(manifest).toString()
        : await _tags.putIfAbsent(
            (name, size, stat.modified, stat.changed),
            () async => (await sha256.bind(file.openRead()).single).toString(),
          );
    final tag = '"$hash"';
    response.headers
      ..contentType = manifest != null ? ContentType.json : ContentType.binary
      ..set('Accept-Ranges', 'bytes')
      ..set(
        'Cache-Control',
        manifest != null ? 'no-cache' : 'public, max-age=31536000, immutable',
      )
      ..set('ETag', tag);
    final conditions = request.headers['If-None-Match'] ?? const [];
    if (conditions
        .expand((line) => line.split(','))
        .any((value) => {'*', tag, 'W/$tag'}.contains(value.trim()))) {
      response.statusCode = HttpStatus.notModified;
      return;
    }
    if (request.method == 'HEAD') {
      response.contentLength = size;
      return;
    }

    final range = request.headers['Range']?.join(',');
    final validator = request.headers['If-Range']?.join(',');
    var start = 0, end = size;
    if (range != null && (validator == null || validator == tag)) {
      final bounds = _bounds(range, size);
      if (bounds == null) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set('Content-Range', 'bytes */$size');
        return;
      }
      (start, end) = bounds;
      _ranges++;
      response.statusCode = HttpStatus.partialContent;
      response.headers.set('Content-Range', 'bytes $start-${end - 1}/$size');
    }
    response.contentLength = end - start;
    final stream = manifest == null
        ? file.openRead(start, end)
        : Stream.value(manifest.sublist(start, end));
    await response.addStream(
      stream.map((chunk) {
        _bytes += chunk.length;
        return chunk;
      }),
    );
  }
}

// A single bounded, open-ended or suffix range, with an exclusive end.
(int, int)? _bounds(String range, int size) {
  final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
  if (match == null || size == 0) return null;
  if (match[1]!.isEmpty) {
    final count = int.tryParse(match[2]!);
    if (count == null || count == 0) return null;
    return (size - count.clamp(0, size), size);
  }
  final start = int.tryParse(match[1]!);
  final last = match[2]!.isEmpty ? size - 1 : int.tryParse(match[2]!);
  if (start == null || start >= size || last == null || last < start) {
    return null;
  }
  return (start, last.clamp(start, size - 1) + 1);
}

final class _FixtureClient extends http.BaseClient {
  final String origin;
  final IOClient _client;

  final void Function(String destination, bool allowed)? onAttempt;
  _FixtureClient(this.origin, SecurityContext trust, this.onAttempt)
    : _client = IOClient(
        HttpClient(context: trust)..findProxy = (_) => 'DIRECT',
      );

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = request.url;
    final allowed =
        url.scheme == 'https' && url.userInfo.isEmpty && url.origin == origin;
    onAttempt?.call(allowed ? origin : 'blocked', allowed);
    if (!allowed) {
      throw http.ClientException('Expected the fixture origin', url);
    }
    request.followRedirects = false;
    return _client.send(request);
  }

  @override
  void close() => _client.close();
}

// A config file works with both LibreSSL on macOS and OpenSSL on Linux.
Future<(SecurityContext, SecurityContext)> _credentials() async {
  final dir = await Directory.systemTemp.createTemp('kit-https-');
  File file(String name) => File(p.join(dir.path, name));
  Future<void> run(String args) async {
    final result = await Process.run(
      'openssl',
      args.split(' '),
      workingDirectory: dir.path,
    );
    if (result.exitCode != 0) {
      throw StateError(
        'OpenSSL failed to create the test identity: ${result.stderr}',
      );
    }
  }

  try {
    await file('fixture.cnf').writeAsString('''
[req]
distinguished_name=dn
[dn]
[ca]
basicConstraints=critical,CA:TRUE,pathlen:0
keyUsage=critical,keyCertSign
[server]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
subjectAltName=IP:127.0.0.1
''');
    for (final name in ['ca', 'server']) {
      await run('ecparam -name prime256v1 -genkey -noout -out $name.key');
    }
    await run(
      'req -new -x509 -sha256 -days 1 -key ca.key -out ca.pem '
      '-subj /CN=KitFixtureCA -config fixture.cnf -extensions ca',
    );
    await run(
      'req -new -key server.key -out server.csr '
      '-subj /CN=127.0.0.1 -config fixture.cnf',
    );
    await run(
      'x509 -req -sha256 -days 1 -in server.csr -out server.pem '
      '-CA ca.pem -CAkey ca.key -set_serial 1 -extfile fixture.cnf -extensions server',
    );
    final identity = SecurityContext()
      ..useCertificateChainBytes(await file('server.pem').readAsBytes())
      ..usePrivateKeyBytes(await file('server.key').readAsBytes());
    final trust = SecurityContext()
      ..setTrustedCertificatesBytes(await file('ca.pem').readAsBytes());
    return (identity, trust);
  } finally {
    await dir.delete(recursive: true);
  }
}
