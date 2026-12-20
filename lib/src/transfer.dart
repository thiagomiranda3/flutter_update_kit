// An interrupted file is untrusted scratch data. A strong ETag or HTTP date
// allows If-Range. Every successful path must pass the signed whole-file hash.
part of 'core.dart';

String? _validator(Map<String, String> headers) {
  final etag = headers['etag'];
  if (etag != null && RegExp(r'^"[!#-~]{0,512}"$').hasMatch(etag)) return etag;
  final modified = headers['last-modified'];
  if (modified == null || modified.length > 64) return null;
  try {
    return HttpDate.format(HttpDate.parse(modified));
  } on Object {
    return null;
  }
}

// This record only hints at resumption. The server must honor If-Range,
// and the whole file must match the signed digest before installation.
Future<({String tag, int count})?> _resumeRecord(
  File partial,
  File marker,
  int size,
) async {
  final hasData = await _regularOrAbsent(partial);
  final hasMarker = await _regularOrAbsent(marker);
  if (!hasData || !hasMarker || await marker.length() > 520) return null;
  final count = await partial.length();
  if (count <= 0 || count >= size) return null;
  try {
    final raw = utf8.decode(await marker.readAsBytes());
    final tag = _validator({'etag': raw, 'last-modified': raw});
    return tag == null ? null : (tag: tag, count: count);
  } on FormatException {
    return null;
  }
}

/// A response rejected by the native feed or artifact client.
/// [uri] refers to the requested object, never its temporary signed URL.
/// Prefer the numeric fields for diagnostics. Object paths may be private.
class UpdateHttpException extends HttpException {
  /// Response status, including the original status during a cooldown.
  final int statusCode;

  /// UTC deadline for this origin, if the server requested a delay.
  final DateTime? retryAt;

  /// True when a previous response prevented a new network request.
  final bool fromCooldown;

  UpdateHttpException._(
    this.statusCode,
    Uri uri, {
    this.retryAt,
    this.fromCooldown = false,
    bool oversized = false,
  }) : super(
         oversized
             ? 'HTTP $statusCode or oversized response'
             : 'HTTP $statusCode',
         uri: uri,
       );
}

class _MissingFile extends UpdateHttpException {
  _MissingFile(super.statusCode, super.uri) : super._();
}

class _TransientHttp extends UpdateHttpException {
  _TransientHttp(
    super.statusCode,
    super.uri,
    DateTime? until, {
    super.fromCooldown,
  }) : super._(retryAt: until);
}

bool _temporary(Object e) =>
    e is TimeoutException ||
    e is SocketException ||
    e is _TransientHttp ||
    (e is http.ClientException && e is! http.RequestAbortedException);

Future<bool> _hashFile(
  String path,
  String expected, [
  void Function()? check,
]) async {
  final stream = File(path).openRead().map((bytes) {
    check?.call();
    return bytes;
  });
  return (await sha256.bind(stream).first).toString() == expected;
}

// Index by content instead of assuming that an unchanged block remains
// at its old offset. Filesystem and hashing work stays off Flutter's UI.
Future<Map<int, int>> _seedOffsets(
  String path,
  List<String> blocks,
  void Function() check,
) async {
  final seed = File(path);
  if (await seed.length() > _installerLimit) return <int, int>{};
  final targets = blocks.toSet();
  final offsets = <String, int>{};
  final input = await seed.open();
  try {
    for (
      int offset = 0;
      offset < _installerLimit && targets.isNotEmpty;
      offset += Artifact.blockSize
    ) {
      check();
      final bytes = await input.read(Artifact.blockSize);
      if (bytes.isEmpty) break;
      final hash = sha256.convert(bytes).toString();
      if (targets.remove(hash)) offsets[hash] = offset;
    }
  } finally {
    await input.close();
  }
  return <int, int>{
    for (int i = 0; i < blocks.length; i++)
      if (offsets.containsKey(blocks[i])) i: offsets[blocks[i]]!,
  };
}

/// A payload request would exceed the caller's per-download byte allowance.
/// This is a request planning limit. It excludes metadata, headers, server
/// error responses and any extra data sent by a misbehaving server.
class TransferLimitException implements Exception {
  /// Allowance for this operation.
  final int limit;

  /// Payload bytes received or reserved by simultaneous requests.
  final int committed;

  /// Additional bytes required for the denied request.
  final int requested;

  TransferLimitException._(this.limit, this.committed, this.requested);

  @override
  String toString() => 'Update would exceed the transfer limit';
}

// One operation may switch from a patch to its installer. Keep the
// allowance shared even though each artifact has its own speed samples.
class _TransferBudget {
  final int limit;
  int _committed = 0;

  _TransferBudget(this.limit) {
    if (limit < 0) throw ArgumentError.value(limit, 'maxTransferBytes');
  }

  // Reserve synchronously before credentials or network I/O. Other ranges
  // cannot spend these bytes while a response is still in flight.
  void reserve(int bytes) {
    if (bytes > limit - _committed) {
      throw TransferLimitException._(limit, _committed, bytes);
    }
    _committed += bytes;
  }

  void release(int unused) => _committed -= unused;
}

// Meter accepted response body bytes before assembly, including discarded
// ranges and compressed frames. A shared request contributes exactly once.
class _TransferMeter {
  final _TransferBudget? budget;
  _TransferMeter(this.budget);

  final clock = Stopwatch()..start();
  int transferred = 0;
  int get speed => transferred * 1000000 ~/ max(1, clock.elapsedMicroseconds);
}

extension _Transfer on UpdateKit {
  Future<void> _retry(Future<void> Function() action, Uri url) async {
    for (int attempt = 0; ; attempt++) {
      if (_cancelled || _closed) throw http.RequestAbortedException(url);
      try {
        await action();
        return;
      } catch (error) {
        if (_cancelled || _closed) throw http.RequestAbortedException(url);
        if (attempt >= retries || !_temporary(error)) rethrow;
        var delay = Duration(milliseconds: 250 << attempt);
        if (error is _TransientHttp) {
          final until = _cooldowns[error.uri!.origin]?.until;
          if (until != null) {
            final remaining = until.difference(DateTime.now().toUtc());
            if (remaining > const Duration(seconds: 30)) rethrow;
            if (remaining > delay) delay = remaining;
          }
        }
        _emit(Phase.retrying, error: error);
        final abort = _abort = Completer<void>();
        final timer = Timer(delay + const Duration(milliseconds: 1), () {
          if (!abort.isCompleted) abort.complete();
        });
        try {
          await abort.future;
        } finally {
          timer.cancel();
          _abort = null;
        }
      }
    }
  }

  Uri? _compressedAsset(Update update, Artifact asset) =>
      asset.hasZstd && zstdPath != null
      ? (update._assets.isEmpty
            ? update._directory.resolve('${asset.name}.zst')
            : update._assets['${asset.name}.zst'])
      : null;

  Future<int> _savedBytes(String id, Artifact asset) async {
    try {
      final record = await _resumeRecord(
        _file('$id.part'),
        _file('$id.validator'),
        asset.size,
      );
      return record?.count ?? 0;
    } on FileSystemException {
      // An unreadable resume hint never invalidates a signed offer.
      return 0;
    }
  }

  Future<_TransferMeter> _transfer(
    Update update,
    String id,
    File destination,
    File? seed, {
    Artifact? alternate,
    bool useDifferential = true,
    _TransferBudget? budget,
  }) async {
    final asset = alternate ?? update.artifact!;
    final url = update._assets.isEmpty
        ? update._directory.resolve(asset.name)
        : (update._assets[asset.name] ??
              (throw const FormatException('Missing private asset')));
    final compressed = _compressedAsset(update, asset);
    final partial = _file('$id.part');
    final marker = _file('$id.validator');
    final meter = _TransferMeter(budget);
    var fullOnly = false;
    var preservePrefix = false;

    Future<void> checkSpace(int prefix) async {
      // Use the selected artifact, including a code-only alternative.
      // A rejected If-Range or bad reconstruction needs a full preflight.
      final probe = freeBytes;
      if (probe == null) return;
      preservePrefix = prefix > 0;
      requireUpdateSpace(
        UpdateSpacePhase.download,
        requiredBytes: asset.size - prefix,
        availableBytes: await probe(_root),
        reserveBytes: reserveBytes,
      );
      preservePrefix = false;
      if (_cancelled || _closed) throw http.RequestAbortedException(url);
    }

    Future<void> erase() async {
      if (await marker.exists()) await marker.delete();
      if (await partial.exists()) await partial.delete();
    }

    Future<void> attempt() async {
      if (_cancelled || _closed) throw http.RequestAbortedException(url);
      final verifiedCache = <String>{};
      var assembled = false;
      final record = await _resumeRecord(partial, marker, asset.size);
      String? tag = fullOnly ? null : record?.tag;
      var count = fullOnly ? 0 : record?.count ?? 0;
      if (tag == null) await erase();
      await checkSpace(count);
      if (count == 0) await partial.create(exclusive: true);
      final output = await partial.open(
        mode: count == 0 ? FileMode.write : FileMode.append,
      );
      Future<void> append(List<int> bytes) async {
        if (_cancelled) throw http.RequestAbortedException(url);
        _require(count + bytes.length <= asset.size, 'Excess artifact bytes');
        if (count + bytes.length == asset.size) _canPause = false;
        await output.writeFrom(bytes);
        count += bytes.length;
        _canPause = alternate == null && tag != null && count < asset.size;
        _emit(
          Phase.downloading,
          version: update.release.version,
          received: count,
          total: asset.size,
          transferred: meter.transferred,
          bytesPerSecond: meter.speed,
        );
      }

      try {
        try {
          if (tag != null) {
            await _fetch(
              url,
              asset.size - count,
              append,
              meter: meter,
              offset: count,
              size: asset.size,
              ifRange: tag,
            );
          } else if (useDifferential && !fullOnly && asset.chunks.isNotEmpty) {
            await _rebuildChunks(
              asset,
              url,
              seed,
              compressed,
              verifiedCache,
              meter,
              append,
            );
          } else if (useDifferential &&
              !fullOnly &&
              seed != null &&
              asset.blocks.isNotEmpty &&
              await seed.exists()) {
            await _reconstruct(asset, url, seed, meter, append);
          }
        } on _RangeUnavailable {
          final wasResuming = tag != null;
          if (await marker.exists()) await marker.delete();
          tag = null;
          await output.truncate(0);
          await output.setPosition(0);
          if (wasResuming) await checkSpace(0);
          count = 0;
        }
        assembled = count != 0;
        if (!assembled) {
          await _fetch(
            url,
            asset.size,
            append,
            meter: meter,
            onHeaders: (headers) async {
              // A mirror may take over after headers but before any bytes.
              // Only its validator can describe the data about to be written.
              if (await _regularOrAbsent(marker)) await marker.delete();
              final validator = tag = _validator(headers);
              if (validator != null) {
                await marker.create(exclusive: true);
                await marker.writeAsString(validator, flush: true);
              }
            },
          );
        }
        await output.flush();
      } finally {
        _canPause = false;
        await output.close();
      }
      if (_cancelled) throw http.RequestAbortedException(url);
      if (count < asset.size) {
        throw http.ClientException('Incomplete download', url);
      }
      final valid = count == asset.size && await _valid(partial, asset);
      // An intact validator cannot prove a partial file survived a crash.
      // Restart a bad reconstruction once, bypassing all local ingredients.
      if (!valid && assembled && !fullOnly) {
        fullOnly = true;
        await erase();
        return attempt();
      }
      _require(valid, 'Artifact integrity failure');
      if (_cancelled) throw http.RequestAbortedException(url);
      await partial.rename(destination.path);
      if (asset.chunks.isNotEmpty && cacheBytes > 0) {
        try {
          await _remember(asset, destination, verifiedCache);
        } on FileSystemException {
          // A cache failure cannot invalidate the verified installer.
        }
      }
      if (await marker.exists()) await marker.delete();
    }

    Future<_TransferMeter> transfer() async {
      try {
        await _retry(attempt, url);
        meter.clock.stop();
        return meter;
      } catch (error) {
        if (preservePrefix) rethrow;
        if (_pauseRequested &&
            error is http.RequestAbortedException &&
            await _regularOrAbsent(marker) &&
            await _regularOrAbsent(partial)) {
          final received = await partial.length();
          if (received > 0 && received < asset.size) {
            throw DownloadPaused._(
              update,
              received,
              meter.transferred,
              meter.speed,
            );
          }
        }
        if ((!_temporary(error) && error is! TransferLimitException) ||
            !await marker.exists()) {
          await erase();
        }
        rethrow;
      }
    }

    // Contention must leave any saved prefix intact. Acquire outside
    // transfer's error recovery, before opening the partial file.
    return asset.chunks.isNotEmpty && cacheBytes > 0
        ? _usingChunks(transfer)
        : transfer();
  }
}

// Only buffer the declared length. Hash each block as it arrives.
FileRead<Uint8List> _readPayload(String path, int size, String expected) =>
    (check) async {
      final bytes = Uint8List(size);
      var count = 0;
      final stream = File(path).openRead().map((chunk) {
        check();
        final end = count + chunk.length;
        _require(end <= size, 'Unexpected payload length');
        bytes.setRange(count, end, chunk);
        count = end;
        return chunk;
      });
      final digest = await sha256.bind(stream).first;
      _require(count == size, 'Truncated payload');
      _require(digest.toString() == expected, 'Payload changed');
      return bytes;
    };
