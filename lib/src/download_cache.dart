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

/// Manage transfer scratch space without changing the selected release.
extension DownloadCache on UpdateKit {
  /// Measures interrupted transfers for this contract. Set
  /// [includeSharedChunks] to include the cache shared by this app and target
  /// across releases, ABIs and channels, even if caching is now disabled.
  Future<DownloadCacheUsage> downloadCacheUsage({
    bool includeSharedChunks = false,
  }) => _inspectCache(remove: false, shared: includeSharedChunks);

  /// Deletes only recognized temporary downloads, reporting removed files.
  /// Completed modules, staged installers and activation metadata survive.
  /// The next attempt may need a full download. Coordinate with other app
  /// processes before including the shared chunk cache. A filesystem error
  /// can leave a partial cleanup, which is safe to retry.
  Future<DownloadCacheUsage> clearDownloadCache({
    bool includeSharedChunks = false,
  }) => _inspectCache(remove: true, shared: includeSharedChunks);

  Future<DownloadCacheUsage> _inspectCache({
    required bool remove,
    required bool shared,
  }) => _run(() {
    Future<DownloadCacheUsage> visit() =>
        _visitCache(remove: remove, shared: shared);
    return shared ? _usingChunks(visit) : visit();
  });

  Future<DownloadCacheUsage> _visitCache({
    required bool remove,
    required bool shared,
  }) async {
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
        final size = await node.length();
        if (remove) await node.delete();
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
    final event = lastEvent;
    if (remove &&
        event != null &&
        event.received > 0 &&
        (event.phase == Phase.available || event.error is DownloadPaused)) {
      _emit(Phase.available, version: event.version, update: event.update);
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
