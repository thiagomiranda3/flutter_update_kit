// Versioned FastCDC variant. Gear boundaries are independent of I/O buffer
// sizes. SHA-256 authenticates each chunk and the final assembled artifact.
part of 'core.dart';

/// A content-defined transfer range, optionally paired with a compressed frame.
class ContentChunk {
  /// Decoded length in bytes.
  final int size;

  /// SHA-256 of the uncompressed bytes.
  final String digest;

  /// Smallest regular range. The last one may be shorter.
  static const minimum = 256 * 1024;

  /// Target boundary distance in bytes.
  static const normal = 1024 * 1024;

  /// Maximum decoded length of a range.
  static const maximum = 4 * normal;

  /// Compressed length when a sidecar is present.
  final int? frameSize;

  /// Digest of the compressed frame before decompression.
  final String? frameDigest;

  /// Validates the range size and paired frame metadata.
  ContentChunk(this.size, this.digest, [this.frameSize, this.frameDigest]) {
    _require(
      (frameSize == null && frameDigest == null) ||
          (frameSize != null &&
              frameSize! > 0 &&
              frameSize! <= maximum + 65536 &&
              _digest.hasMatch(frameDigest ?? '')),
      'Invalid frame',
    );
    _require(
      size > 0 && size <= maximum && _digest.hasMatch(digest),
      'Bad content chunk',
    );
  }

  /// Encodes a compact signed range descriptor.
  List<Object> toJson() => [
    size,
    digest,
    if (frameSize != null) ...[frameSize!, frameDigest!],
  ];

  static final _gear = List<int>.generate(256, (i) {
    final bytes = sha256.convert([i]).bytes;
    return bytes.take(4).fold<int>(0, (a, b) => (a << 8) | b);
  });

  /// Scans a local file in a worker isolate and returns ordered ranges.
  static Future<List<ContentChunk>> scan(File file) async {
    final path = file.path;
    return Isolate.run(() => _scan(path));
  }

  // Construct the closure outside the transfer, which also captures the kit.
  static FileRead<List<ContentChunk>> _seed(String path) =>
      (check) => _scan(path, check);

  static Future<List<ContentChunk>> _scan(
    String path, [
    void Function()? check,
  ]) async {
    final input = File(path).openSync();
    final chunks = <ContentChunk>[];
    final buffer = Uint8List(maximum);
    int start = 0;
    try {
      final length = input.lengthSync();
      _require(length <= _installerLimit, 'Oversized input');
      int available = 0;
      while (start < length) {
        final end = min(maximum, length - start);
        while (available < end) {
          final n = check == null
              ? input.readIntoSync(buffer, available, end)
              : await input.readInto(buffer, available, end);
          check?.call();
          if (n == 0) throw const FileSystemException('Input changed');
          available += n;
        }
        int hash = 0, cut = min(minimum, end);
        while (cut < end) {
          final mask = cut < normal ? 0x1fffff : 0x7ffff;
          hash = ((hash << 1) + _gear[buffer[cut++]]) & 0xffffffff;
          if ((hash & mask) == 0) break;
        }
        chunks.add(
          ContentChunk(
            cut,
            sha256.convert(Uint8List.sublistView(buffer, 0, cut)).toString(),
          ),
        );
        start += cut;
        available -= cut;
        if (available > 0) buffer.setRange(0, available, buffer, cut);
      }
      return chunks;
    } finally {
      input.closeSync();
    }
  }
}

// One decoded chunk budget shared across concurrent ranges and batches.
// The estimator and downloader must agree on which requests can be shared.
class _ReuseWindow<T extends Object> {
  final _entries = <(String, int), T>{};
  int _bytes = 0;

  ({T value, bool reused}) lookup(ContentChunk chunk, T Function() create) {
    final key = (chunk.digest, chunk.size);
    final existing = _entries.remove(key);
    if (existing != null) {
      _entries[key] = existing;
      return (value: existing, reused: true);
    }
    while (_bytes + chunk.size > ContentChunk.maximum) {
      final oldest = _entries.keys.first;
      _entries.remove(oldest);
      _bytes -= oldest.$2;
    }
    final value = _entries[key] = create();
    _bytes += chunk.size;
    return (value: value, reused: false);
  }
}

typedef _ChunkPiece = ({Uint8List bytes, int transferred});

// Keep the updater, network adapters and shared Future window out of workers.
Future<bool> _chunkMatches(Uint8List bytes, String expected) {
  if (bytes.length < ContentChunk.minimum) {
    return Future.value(sha256.convert(bytes).toString() == expected);
  }
  final payload = TransferableTypedData.fromList([bytes]);
  return Isolate.run(
    () =>
        sha256.convert(payload.materialize().asUint8List()).toString() ==
        expected,
  );
}

// A single chunk is capped at 4 MiB. Read directly into the result buffer
// instead of allocating another stream of blocks for every local cache hit.
FileRead<Uint8List> _readChunk(String path, ContentChunk chunk, int? offset) =>
    (check) async {
      final input = await File(path).open();
      try {
        if (offset != null) {
          await input.setPosition(offset);
        } else {
          _require(await input.length() == chunk.size, 'Changed cache entry');
        }
        check();
        final data = await input.read(chunk.size);
        check();
        _require(
          data.length == chunk.size &&
              sha256.convert(data).toString() == chunk.digest,
          'Invalid cached bytes',
        );
        return data;
      } finally {
        await input.close();
      }
    };

extension _ChunkTransfer on UpdateKit {
  Directory get _cache => Directory(
    p.join(
      _root.parent.path,
      'chunks-${sha256.convert(utf8.encode(jsonEncode([app, target])))}',
    ),
  );

  Future<Map<String, File>> _entries() async {
    if (cacheBytes == 0) return {};
    final dir = _cache;
    if (!await dir.exists()) return {};
    await _requireDirectory(dir);
    return {
      await for (final node in dir.list(followLinks: false))
        if (node is File && _digest.hasMatch(p.basename(node.path)))
          p.basename(node.path): node,
    };
  }

  Future<void> _remember(
    Artifact asset,
    File file,
    Set<String> verified,
  ) async {
    // One probe per transfer, even on platforms where it starts a process.
    // Leave room for the descriptor and journal still to be committed.
    var writable = cacheBytes;
    if (freeBytes != null) {
      final remaining =
          await _budget(_root) - _manifestLimit - UpdateKit._journalLimit;
      if (remaining <= 0) return;
      writable = remaining;
    }
    final dir = await _cache.create(recursive: true);
    final files = await _entries();
    final lengths = <String, int>{};
    final dates = <String, DateTime>{};
    var used = 0;
    for (final e in files.entries) {
      final stat = await e.value.stat();
      used += stat.size;
      lengths[e.key] = stat.size;
      dates[e.key] = stat.modified;
    }
    final order = files.keys.toList()
      ..sort((a, b) => dates[a]!.compareTo(dates[b]!));
    while (used > cacheBytes && order.isNotEmpty) {
      final oldest = order.removeAt(0);
      await files.remove(oldest)!.delete();
      used -= lengths.remove(oldest)!;
    }
    final input = await file.open();
    try {
      int position = 0;
      for (final c in asset.chunks) {
        if (_cancelled) return;
        final start = position;
        position += c.size;
        if (c.size > cacheBytes || c.size > writable) continue;
        final existing = files[c.digest];
        if (existing != null) {
          // Only skip the second hash for cache hits verified during this
          // attempt. Future reads always authenticate their own bytes.
          if (lengths[c.digest] == c.size &&
              (verified.contains(c.digest) ||
                  await _hashFile(existing.path, c.digest))) {
            order.remove(c.digest);
            order.add(c.digest);
            await existing.setLastModified(DateTime.now());
            continue;
          }
          used -= lengths[c.digest]!;
          order.remove(c.digest);
          await existing.delete();
        }
        while (used + c.size > cacheBytes && order.isNotEmpty) {
          final oldest = order.removeAt(0);
          await files.remove(oldest)!.delete();
          used -= lengths.remove(oldest)!;
        }
        await input.setPosition(start);
        final bytes = await input.read(c.size);
        final temp = File(p.join(dir.path, '.${c.digest}.tmp'));
        files[c.digest] = await _replaceLocal(
          File(p.join(dir.path, c.digest)),
          temp,
          bytes,
        );
        lengths[c.digest] = c.size;
        if (freeBytes != null) writable -= c.size;
        used += c.size;
        order.add(c.digest);
      }
    } finally {
      await input.close();
    }
  }

  Future<void> _rebuildChunks(
    Artifact asset,
    Uri url,
    File? seed,
    Uri? compressed,
    Set<String> verified,
    Future<void> Function(List<int>, {bool local, int? wireBytes}) append,
  ) async {
    final positions = <String, int>{};
    if (seed != null &&
        await seed.exists() &&
        await seed.length() <= _installerLimit) {
      try {
        var position = 0;
        final chunks = await _readInWorker(ContentChunk._seed(seed.path));
        for (final c in chunks) {
          positions[c.digest] = position;
          position += c.size;
        }
      } on FileSystemException {
        positions.clear();
      }
    }
    var cached = <String, File>{};
    try {
      cached = await _entries();
    } on FileSystemException {
      /* unreachable cache */
    }
    final frameOffsets = <int>[];
    int packed = 0;
    int cost = 0;
    final offsets = <int>[];
    var cursor = 0;
    final costWindow = _ReuseWindow<bool>();
    for (final c in asset.chunks) {
      frameOffsets.add(packed);
      packed += c.frameSize ?? 0;
      offsets.add(cursor);
      cursor += c.size;
      if (!costWindow.lookup(c, () => true).reused &&
          !positions.containsKey(c.digest) &&
          !cached.containsKey(c.digest)) {
        cost +=
            (compressed == null ? c.size : min(c.size, c.frameSize!)) + 16384;
      }
    }
    if (cost >= asset.size) return;
    var failed = false;
    void checkGroup() {
      if (failed || _cancelled) throw http.RequestAbortedException(url);
    }

    Future<_ChunkPiece> load(int i) async {
      checkGroup();
      final c = asset.chunks[i];
      final offset = positions[c.digest];
      final cache = cached[c.digest];
      if (offset != null || cache != null) {
        try {
          final path = (offset != null ? seed! : cache!).path;
          final data = await _readInWorker(_readChunk(path, c, offset));
          if (offset == null) verified.add(c.digest);
          return (bytes: data, transferred: 0);
        } on FileSystemException {
          /* Re-fetch missing data. */
        } on FormatException {
          /* The seed or cache entry changed since the initial scan. */
        }
      }
      checkGroup();
      final builder = BytesBuilder(copy: false);
      if (compressed != null && c.frameSize! < c.size) {
        try {
          await _fetch(
            compressed,
            c.frameSize!,
            builder.add,
            offset: frameOffsets[i],
            size: packed,
          );
          final frame = builder.takeBytes();
          if (!await _chunkMatches(frame, c.frameDigest!)) {
            throw const _RangeUnavailable();
          }
          checkGroup();
          final inflated = await _inflate(frame, c.size);
          if (!await _chunkMatches(inflated, c.digest)) {
            throw const _RangeUnavailable();
          }
          return (bytes: inflated, transferred: c.frameSize!);
        } on _TransientHttp {
          // Do not turn a rate limit into an immediate full download.
          rethrow;
        } on http.RequestAbortedException {
          rethrow;
        } on Exception {
          throw const _RangeUnavailable();
        }
      }
      await _fetch(
        url,
        c.size,
        builder.add,
        offset: offsets[i],
        size: asset.size,
      );
      final data = builder.takeBytes();
      if (!await _chunkMatches(data, c.digest)) {
        throw const _RangeUnavailable();
      }
      return (bytes: data, transferred: c.size);
    }

    // Future.wait still joins every file read and decoder before cleanup.
    // Preserve the triggering error even if an aborted sibling settles first.
    late Object cause;
    late StackTrace trace;
    Future<_ChunkPiece> guardedLoad(int i) async {
      try {
        return await load(i);
      } catch (error, stack) {
        if (!failed) {
          failed = true;
          cause = error;
          trace = stack;
          _abortRequests();
        }
        Error.throwWithStackTrace(cause, trace);
      }
    }

    final window = _ReuseWindow<Future<_ChunkPiece>>();
    Future<_ChunkPiece> shared(int index) {
      final hit = window.lookup(asset.chunks[index], () => guardedLoad(index));
      if (!hit.reused) return hit.value;
      // Only the first occurrence counts towards network progress.
      return hit.value.then((piece) => (bytes: piece.bytes, transferred: 0));
    }

    for (int start = 0; start < asset.chunks.length; start += parallelism) {
      final group = await Future.wait([
        for (
          int i = start;
          i < min(start + parallelism, asset.chunks.length);
          i++
        )
          shared(i),
      ]);
      for (final piece in group) {
        await append(
          piece.bytes,
          local: piece.transferred == 0,
          wireBytes: piece.transferred,
        );
      }
    }
  }
}
