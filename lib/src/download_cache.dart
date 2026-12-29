// Optional housekeeping, limited to regenerable transport files. Activation
// journals, policies, signatures and complete installations are out of scope.
part of 'core.dart';

/// Counts and logical file sizes for reusable or unfinished transfers.
/// Shared chunks are included only when explicitly requested.
typedef DownloadCacheUsage = ({
  int temporaryFiles,
  int temporaryBytes,
  int chunkFiles,
  int chunkBytes,
});

final _temporaryDownload = RegExp(
  r'^(?:[0-9a-f]{64}\.(?:part|validator)|aot-[0-9a-f]{64}\.(?:part|validator|aot))$',
);
final _chunkDownload = RegExp(r'^(?:[0-9a-f]{64}|\.[0-9a-f]{64}\.tmp)$');

// A resumed download can append to a prefix long after the validator was
// written. Keep both files if either one has been modified since the cutoff.
Future<bool> _olderThan(File file, DateTime cutoff) async {
  if (!(await file.lastModified()).isBefore(cutoff)) return false;
  final companion = switch (p.extension(file.path)) {
    '.part' => '.validator',
    '.validator' => '.part',
    _ => null,
  };
  if (companion == null) return true;
  final path = p.setExtension(file.path, companion);
  final type = await FileSystemEntity.type(path, followLinks: false);
  return type == FileSystemEntityType.notFound ||
      (type == FileSystemEntityType.file &&
          (await File(path).lastModified()).isBefore(cutoff));
}

/// Manage transfer scratch space without changing the selected release.
extension DownloadCache on UpdateKit {
  /// Measures interrupted transfers for this contract. Set
  /// [includeSharedChunks] to include the cache shared by this app and target
  /// across releases, ABIs and channels, even if caching is now disabled.
  /// With [modifiedBefore], count only files last modified strictly before
  /// the cutoff. A partial download and its validator use the newer time.
  Future<DownloadCacheUsage> downloadCacheUsage({
    bool includeSharedChunks = false,
    DateTime? modifiedBefore,
  }) => _inspectCache(
    remove: false,
    shared: includeSharedChunks,
    cutoff: modifiedBefore,
  );

  /// Deletes only recognized temporary downloads, reporting removed files.
  /// Completed modules, staged installers and activation metadata survive.
  /// The next attempt may need a full download. Coordinate with other app
  /// processes before including the shared chunk cache. A filesystem error
  /// can leave a partial cleanup, which is safe to retry.
  /// Use the same [modifiedBefore] cutoff as [downloadCacheUsage] to keep
  /// recent downloads, including their older validators.
  Future<DownloadCacheUsage> clearDownloadCache({
    bool includeSharedChunks = false,
    DateTime? modifiedBefore,
  }) => _inspectCache(
    remove: true,
    shared: includeSharedChunks,
    cutoff: modifiedBefore,
  );

  Future<DownloadCacheUsage> _inspectCache({
    required bool remove,
    required bool shared,
    required DateTime? cutoff,
  }) => _run(() {
    Future<DownloadCacheUsage> visit() =>
        _visitCache(remove: remove, shared: shared, cutoff: cutoff);
    return shared ? _usingChunks(visit) : visit();
  });

  Future<DownloadCacheUsage> _visitCache({
    required bool remove,
    required bool shared,
    required DateTime? cutoff,
  }) async {
    final event = lastEvent;
    final pending =
        remove &&
            event != null &&
            event.received > 0 &&
            (event.phase == Phase.available || event.error is DownloadPaused)
        ? event.update
        : null;
    final activeId = cutoff != null && pending != null
        ? _id(pending.release)
        : null;
    var removedActive = false;

    Future<({int files, int bytes})> scan(
      Directory directory,
      RegExp allowed,
    ) async {
      var files = 0;
      var bytes = 0;
      await for (final node in directory.list(followLinks: false)) {
        if (_closed || _cancelled) throw http.RequestAbortedException(feed);
        if (node is! File || !allowed.hasMatch(p.basename(node.path))) continue;
        if (!await _regularOrAbsent(node)) continue;
        if (cutoff != null && !await _olderThan(node, cutoff)) continue;
        final size = await node.length();
        if (remove) {
          if (_closed || _cancelled) throw http.RequestAbortedException(feed);
          await node.delete();
          if (activeId != null &&
              p.basenameWithoutExtension(node.path) == activeId) {
            removedActive = true;
          }
        }
        bytes += size;
        files++;
      }
      return (files: files, bytes: bytes);
    }

    final chunks = _cache;
    final include =
        shared &&
        await FileSystemEntity.type(chunks.path, followLinks: false) !=
            FileSystemEntityType.notFound;
    if (include) await _requireDirectory(chunks);
    final local = await scan(_root, _temporaryDownload);
    if (pending != null && (cutoff == null || removedActive)) {
      _emit(Phase.available, version: pending.release.version, update: pending);
    }
    final cached = include
        ? await scan(chunks, _chunkDownload)
        : (files: 0, bytes: 0);
    return (
      temporaryFiles: local.files,
      temporaryBytes: local.bytes,
      chunkFiles: cached.files,
      chunkBytes: cached.bytes,
    );
  }
}
