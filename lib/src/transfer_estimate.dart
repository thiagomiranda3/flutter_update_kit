// Estimate network bytes for one installer and optional prior file. This
// shares the downloader's range policy and never opens a network connection.
part of 'core.dart';

/// Estimated overhead per GET in equivalent bytes for comparing transfer
/// strategies. Excluded from reported downloaded bytes.
const transferRequestCost = 16 * 1024;

/// Expected body bytes and GET count for one artifact, excluding retries
/// and metadata. Differential includes resuming from a saved prefix.
typedef TransferEstimate = ({int bytes, int requests, bool differential});

/// Predict the transfer for a client with a specific previous installer.
extension InstallerTransferEstimate on Artifact {
  /// Uses [reuseFrom] as the local installer seed. The file must be readable.
  /// Enable [useZstd] only for clients able to decode the published frames.
  /// Server range support and a stable local file are assumed. This estimate
  /// is advisory and must never substitute for signature or disk checks.
  Future<TransferEstimate> estimateTransfer({
    File? reuseFrom,
    bool useZstd = false,
  }) async {
    if (chunks.isNotEmpty) {
      final hashes = <String>{};
      if (reuseFrom != null && await reuseFrom.length() <= _installerLimit) {
        for (final chunk in await ContentChunk.scan(reuseFrom)) {
          hashes.add(chunk.digest);
        }
      }
      return _estimateChunks(this, hashes.contains, useZstd && hasZstd);
    }
    if (blocks.isEmpty || reuseFrom == null) return _fullTransfer(this);
    final path = reuseFrom.path;
    final reusable = await Isolate.run(() => _seedOffsets(path, blocks, () {}));
    return _estimateBlocks(this, reusable);
  }
}

TransferEstimate _estimateBlocks(Artifact asset, Map<int, int> reusable) {
  if (reusable.isEmpty) return _fullTransfer(asset);
  var requests = 0;
  var bytes = 0;
  for (var i = 0; i < asset.blocks.length; i++) {
    if (reusable.containsKey(i)) continue;
    if (i == 0 || reusable.containsKey(i - 1)) requests++;
    bytes += min(Artifact.blockSize, asset.size - i * Artifact.blockSize);
  }
  return (bytes: bytes, requests: requests, differential: true);
}

TransferEstimate _fullTransfer(Artifact asset) =>
    (bytes: asset.size, requests: 1, differential: false);

// A run of missing, adjacent frames can share one HTTP request. Keep the
// same upper bound as a single chunk. Decoders still run per signed frame.
class _FrameRange {
  final int first;
  int last;
  int length;
  _FrameRange(this.first, this.length) : last = first;
}

TransferEstimate _estimateChunks(
  Artifact asset,
  bool Function(String digest) local,
  bool compressed, {
  Map<int, _FrameRange>? ranges,
}) {
  final window = _ReuseWindow<bool>();
  var bytes = 0;
  var requests = 0;
  _FrameRange? run;
  for (final (index, c) in asset.chunks.indexed) {
    if (window.lookup(c, () => true).reused || local(c.digest)) continue;
    if (compressed && c.frameSize! < c.size) {
      final size = c.frameSize!;
      bytes += size;
      if (run != null &&
          run.last + 1 == index &&
          run.length + size <= ContentChunk.maximum) {
        run.last = index;
        run.length += size;
      } else {
        run = _FrameRange(index, size);
        requests++;
      }
      ranges?[index] = run;
    } else {
      bytes += c.size;
      requests++;
    }
  }
  // Use the same 16 KiB request penalty for selection only. Never count
  // that penalty as transferred bytes.
  if (bytes + requests * transferRequestCost >= asset.size) {
    return _fullTransfer(asset);
  }
  return (bytes: bytes, requests: requests, differential: true);
}

/// Estimate the next transfer using this client's local download state.
extension DownloadEstimate on UpdateKit {
  /// Estimates body bytes and requests for a checked module or installer.
  /// Includes existing files, saved progress, FastCDC cache entries, optional
  /// [reuseFrom] and available frame support. Never contacts the server.
  /// Assumes valid cache contents, validators and working byte ranges.
  /// Transfer may still need the entire file. Sparkle owns its downloads.
  Future<TransferEstimate> estimateDownload(Update update, {File? reuseFrom}) =>
      _run(() async {
        final release = (await _verifyDownload(update)).release;
        final result = await _estimateDownload(update, release, reuseFrom);
        if (_cancelled || _closed) throw http.RequestAbortedException(feed);
        return result;
      });

  Future<TransferEstimate> _estimateDownload(
    Update update,
    Release release,
    File? seed,
  ) async {
    final asset = update.artifact!;
    final id = _id(release);
    if (await _valid(_file('$id${p.extension(asset.name)}'), asset)) {
      return (bytes: 0, requests: 0, differential: false);
    }
    final saved = await _savedBytes(id, asset);
    if (saved > 0) {
      return (bytes: asset.size - saved, requests: 1, differential: true);
    }
    seed = await _installerSeed(update, seed);
    if (asset.chunks.isNotEmpty) {
      final compressed = _compressedAsset(update, asset) != null;
      Future<TransferEstimate> estimate() async =>
          (await _planChunks(asset, seed, compressed)).plan;
      return cacheBytes > 0 ? _usingChunks(estimate) : estimate();
    }
    if (seed == null || asset.blocks.isEmpty) return _fullTransfer(asset);
    return _estimateBlocks(asset, await _planBlocks(asset, seed));
  }
}
