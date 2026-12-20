// Read only direct children of a local release directory. Never delegate
// to an HTTP transport. The regular signed feed and installer checks still
// apply, including whole-file validation after range reconstruction.
part of 'core.dart';

final class _OfflineClient extends http.BaseClient {
  static final endpoint = Uri.https('offline.invalid', '/update.json');
  final Directory source;
  final Directory storage;
  _OfflineClient(Directory source, Directory storage)
    : source = source.absolute,
      storage = storage.absolute;

  static void checkPaths(String source, String storage) {
    _require(
      !p.equals(source, storage) &&
          !p.isWithin(source, storage) &&
          !p.isWithin(storage, source),
      'Keep offline media separate from private update storage',
    );
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final uri = request.url;
    final segments = uri.pathSegments;
    _require(
      request.method == 'GET' &&
          uri.origin == endpoint.origin &&
          !uri.hasQuery &&
          !uri.hasFragment &&
          uri.userInfo.isEmpty &&
          segments.length == 1,
      'Invalid offline request',
    );
    final name = segments.single;
    final base = name.endsWith('.zst')
        ? name.substring(0, name.length - 4)
        : name;
    _require(
      _filename.hasMatch(base) &&
          !base.endsWith('.') &&
          !RegExp(
            r'^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])($|\.)',
            caseSensitive: false,
          ).hasMatch(base),
      'Invalid offline release member',
    );
    await _requireDirectory(source);
    final root = await source.resolveSymbolicLinks();
    checkPaths(root, await storage.resolveSymbolicLinks());
    final file = File(p.join(root, name));
    if (!await _regularOrAbsent(file)) {
      return http.StreamedResponse(const Stream.empty(), 404);
    }
    if (!p.equals(await file.resolveSymbolicLinks(), file.path)) {
      throw const FileSystemException('Expected a direct offline release file');
    }
    final size = await file.length();
    final range = request.headers['Range'];
    var start = 0;
    var end = size;
    if (range != null) {
      final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range);
      if (match == null || request.headers.containsKey('If-Range')) {
        return http.StreamedResponse(const Stream.empty(), 416);
      }
      start = int.parse(match[1]!);
      end = int.parse(match[2]!) + 1;
      if (start >= end || end > size) {
        return http.StreamedResponse(const Stream.empty(), 416);
      }
    }
    var cancelled = false;
    if (request is http.AbortableRequest) {
      unawaited(
        request.abortTrigger?.then((_) {
          cancelled = true;
        }),
      );
    }
    final body = file.openRead(start, end).map((bytes) {
      if (cancelled) throw http.RequestAbortedException(uri);
      return bytes;
    });
    return http.StreamedResponse(
      body,
      range == null ? 200 : 206,
      contentLength: end - start,
      request: request,
      headers: {
        if (range != null) 'content-range': 'bytes $start-${end - 1}/$size',
      },
    );
  }
}
