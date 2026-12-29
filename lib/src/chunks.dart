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
      (check) => _scan(path, check: check);

  static Future<List<ContentChunk>> _scan(
    String path, {
    void Function()? check,
    void Function(Uint8List)? onChunk,
  }) async {
    final input = File(path).openSync();
    final chunks = <ContentChunk>[];
    int start = 0;
    try {
      final length = input.lengthSync();
      _require(length <= _installerLimit, 'Oversized input');
      final buffer = Uint8List(min(length, maximum));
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
        final bytes = Uint8List.sublistView(buffer, 0, cut);
        onChunk?.call(bytes);
        chunks.add(ContentChunk(cut, sha256.convert(bytes).toString()));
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
      sharedChunkStorage?.path ?? _root.parent.path,
      'chunks-${sha256.convert(utf8.encode(jsonEncode([app, target])))}',
    ),
  );

  // Acquire after the installation lease. Release before handing control
  // back to the application, so idle installations can share one cache.
  // Both the default and explicit locations use the same physical lock.
  Future<T> _usingChunks<T>(Future<T> Function() work) async {
    if (!exclusiveStorage) return work();
    if (sharedChunkStorage case final dir?) {
      await _requireDirectory(dir);
      if (offlineDirectory case final source?) {
        _OfflineClient.checkPaths(
          await source.resolveSymbolicLinks(),
          await dir.resolveSymbolicLinks(),
        );
      }
    }
    final owner = _StorageOwner.chunks(_cache);
    try {
      return await owner.use(work);
    } finally {
      await owner.close();
    }
  }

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
          await _budget(sharedChunkStorage ?? _root) -
          _manifestLimit -
          UpdateKit._journalLimit;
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
    // Retain the most recent distinct ranges that can coexist. Writing an
    // entire large artifact through a tiny cache would flush and immediately
    // evict most of it. Protect later cache hits from earlier insertions.
    final wanted = <String, ({ContentChunk chunk, int start})>{};
    var position = asset.size, room = cacheBytes;
    for (final chunk in asset.chunks.reversed) {
      position -= chunk.size;
      if (wanted.containsKey(chunk.digest) || chunk.size > cacheBytes) continue;
      if (chunk.size > room) break;
      wanted[chunk.digest] = (chunk: chunk, start: position);
      room -= chunk.size;
    }
    // Wrong lengths cannot be hits. Remove them before budgeting protected
    // entries so oversized damaged files cannot crowd out a fresh range.
    for (final entry in wanted.entries) {
      final length = lengths[entry.key];
      if (length == null || length == entry.value.chunk.size) continue;
      await files.remove(entry.key)!.delete();
      used -= length;
    }
    final order = files.keys.where((key) => !wanted.containsKey(key)).toList()
      ..sort((a, b) => dates[b]!.compareTo(dates[a]!));
    Future<void> makeRoom(int extra) async {
      while (used > cacheBytes - extra && order.isNotEmpty) {
        final oldest = order.removeLast();
        await files.remove(oldest)!.delete();
        used -= lengths.remove(oldest)!;
      }
    }

    await makeRoom(0);
    final input = await file.open();
    try {
      for (final item in wanted.values.toList().reversed) {
        if (_cancelled) return;
        final c = item.chunk;
        final existing = files[c.digest];
        if (existing != null) {
          // Only skip the second hash for cache hits verified during this
          // attempt. Future reads always authenticate their own bytes.
          if (verified.contains(c.digest) ||
              await _hashFile(existing.path, c.digest)) {
            await existing.setLastModified(DateTime.now());
            continue;
          }
          used -= lengths[c.digest]!;
          await existing.delete();
        }
        if (c.size > writable) continue;
        await makeRoom(c.size);
        final start = item.start;
        await input.setPosition(start);
        final bytes = await input.read(c.size);
        final temp = File(p.join(dir.path, '.${c.digest}.tmp'));
        await _replaceLocal(File(p.join(dir.path, c.digest)), temp, bytes);
        writable -= c.size;
        used += c.size;
      }
    } finally {
      await input.close();
    }
  }

  Future<
    ({
      Map<String, int> positions,
      Map<String, File> cached,
      Map<int, _FrameRange> ranges,
      TransferEstimate plan,
    })
  >
  _planChunks(Artifact asset, File? seed, bool compressed) async {
    final positions = <String, int>{};
    try {
      if (seed != null &&
          await seed.exists() &&
          await seed.length() <= _installerLimit) {
        var position = 0;
        for (final c in await _readInWorker(ContentChunk._seed(seed.path))) {
          positions[c.digest] = position;
          position += c.size;
        }
      }
    } on FileSystemException {
      // A missing optional file does not prevent use of the shared cache.
      positions.clear();
    }
    var cached = <String, File>{};
    try {
      cached = await _entries();
    } on FileSystemException {
      /* unreachable cache */
    }
    final ranges = <int, _FrameRange>{};
    final plan = _estimateChunks(
      asset,
      (hash) => positions.containsKey(hash) || cached.containsKey(hash),
      compressed,
      ranges: ranges,
    );
    return (positions: positions, cached: cached, ranges: ranges, plan: plan);
  }

  Future<void> _rebuildChunks(
    Artifact asset,
    Uri url,
    File? seed,
    Uri? compressed,
    Set<String> verified,
    _TransferMeter meter,
    Future<void> Function(List<int>) append,
  ) async {
    final (:positions, :cached, :ranges, :plan) = await _planChunks(
      asset,
      seed,
      compressed != null,
    );
    if (!plan.differential) return;
    final frameOffsets = <int>[];
    int packed = 0;
    final offsets = <int>[];
    var cursor = 0;
    for (final c in asset.chunks) {
      frameOffsets.add(packed);
      packed += c.frameSize ?? 0;
      offsets.add(cursor);
      cursor += c.size;
    }
    var failed = false;
    void checkGroup() {
      if (failed || _cancelled) throw http.RequestAbortedException(url);
    }

    final active = <_FrameRange, Future<Uint8List>>{};
    Future<Uint8List> readFrames(_FrameRange range) async {
      final builder = BytesBuilder(copy: false);
      await _fetch(
        compressed!,
        range.length,
        builder.add,
        meter: meter,
        offset: frameOffsets[range.first],
        size: packed,
      );
      return builder.takeBytes();
    }

    Future<Uint8List> load(int i) async {
      checkGroup();
      final c = asset.chunks[i];
      final offset = positions[c.digest];
      final cache = cached[c.digest];
      if (offset != null || cache != null) {
        try {
          final path = (offset != null ? seed! : cache!).path;
          final data = await _readInWorker(_readChunk(path, c, offset));
          if (offset == null) verified.add(c.digest);
          return data;
        } on FileSystemException {
          /* Re-fetch missing data. */
        } on FormatException {
          /* The seed or cache entry changed since the initial scan. */
        }
      }
      checkGroup();
      if (compressed != null && c.frameSize! < c.size) {
        try {
          // A seed or cache entry may have changed after planning. In that
          // case request its own frame, without disturbing adjacent runs.
          final range = ranges[i] ?? _FrameRange(i, c.frameSize!);
          final pending = active.putIfAbsent(range, () => readFrames(range));
          if (i == range.last) active.remove(range);
          final data = await pending;
          checkGroup();
          final start = frameOffsets[i] - frameOffsets[range.first];
          final frame = Uint8List.sublistView(
            data,
            start,
            start + c.frameSize!,
          );
          if (!await _chunkMatches(frame, c.frameDigest!)) {
            throw const _RangeUnavailable();
          }
          checkGroup();
          final inflated = await _inflate(frame, c.size);
          if (!await _chunkMatches(inflated, c.digest)) {
            throw const _RangeUnavailable();
          }
          return inflated;
        } on TransferLimitException {
          rethrow;
        } on _TransientHttp {
          // Do not turn a rate limit into an immediate full download.
          rethrow;
        } on http.RequestAbortedException {
          rethrow;
        } on Exception {
          throw const _RangeUnavailable();
        }
      }
      final builder = BytesBuilder(copy: false);
      await _fetch(
        url,
        c.size,
        builder.add,
        meter: meter,
        offset: offsets[i],
        size: asset.size,
      );
      final data = builder.takeBytes();
      if (!await _chunkMatches(data, c.digest)) {
        throw const _RangeUnavailable();
      }
      return data;
    }

    // Future.wait still joins every file read and decoder before cleanup.
    // Preserve the triggering error even if an aborted sibling settles first.
    late Object cause;
    late StackTrace trace;
    Future<Uint8List> guardedLoad(int i) async {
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

    final window = _ReuseWindow<Future<Uint8List>>();
    Future<Uint8List> shared(int index) =>
        window.lookup(asset.chunks[index], () => guardedLoad(index)).value;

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
        await append(piece);
      }
    }
  }
}
