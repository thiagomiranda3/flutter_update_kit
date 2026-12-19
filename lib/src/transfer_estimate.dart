// Estimate network bytes for one installer and optional prior file. This
// shares the downloader's range policy and never opens a network connection.
part of 'core.dart';

/// Expected response body bytes and GET count for the installer alone.
/// Excludes metadata, retries, resume markers and any private chunk cache.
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

TransferEstimate _estimateChunks(
  Artifact asset,
  bool Function(String digest) local,
  bool compressed,
) {
  final window = _ReuseWindow<bool>();
  var bytes = 0;
  var requests = 0;
  for (final c in asset.chunks) {
    if (window.lookup(c, () => true).reused || local(c.digest)) continue;
    bytes += compressed ? min(c.size, c.frameSize!) : c.size;
    requests++;
  }
  // Use the same 16 KiB request penalty for selection only. Never count
  // that penalty as transferred bytes.
  if (bytes + requests * 16384 >= asset.size) return _fullTransfer(asset);
  return (bytes: bytes, requests: requests, differential: true);
}
