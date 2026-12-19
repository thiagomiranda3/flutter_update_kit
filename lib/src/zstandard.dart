// Optional host-provided Zstandard executable. The feed cannot pick a tool,
// parameters, or local paths. Verify compressed bytes before decompression.
part of 'core.dart';

Future<Uint8List> _zstd(
  String executable,
  Uint8List input, {
  int? decompressTo,
  Future<void>? cancel,
}) async {
  _require(p.isAbsolute(executable), 'Use a trusted absolute zstd path');
  final child = await Process.start(executable, [
    '-q',
    '-c',
    if (decompressTo != null) ...['-d', '-M8MB'],
  ]);
  final limit = decompressTo ?? ContentChunk.maximum + 65536;
  final builder = BytesBuilder(copy: false);
  var finished = false;
  final exit = child.exitCode.whenComplete(() => finished = true);
  void stop() {
    if (!finished) child.kill(ProcessSignal.sigkill);
  }

  if (cancel != null) unawaited(cancel.then((_) => stop()));
  final timer = Timer(const Duration(seconds: 20), stop);
  try {
    await Future.wait<void>([
      child.stderr.drain<void>(),
      child.stdout.forEach((bytes) {
        if (builder.length + bytes.length > limit) {
          stop();
          throw const FormatException('Oversized Zstandard output');
        }
        builder.add(bytes);
      }),
      () async {
        child.stdin.add(input);
        await child.stdin.close();
      }(),
    ]);
    _require(
      await exit == 0 &&
          (decompressTo == null || builder.length == decompressTo),
      'Invalid Zstandard frame',
    );
    return builder.takeBytes();
  } finally {
    timer.cancel();
    stop();
    await exit;
  }
}

extension _FrameDecoder on UpdateKit {
  Future<Uint8List> _inflate(Uint8List frame, int size) async {
    if (_closed || _cancelled) throw http.RequestAbortedException(feed);
    final abort = Completer<void>();
    _requests.add(abort);
    try {
      return await _zstd(
        zstdPath!,
        frame,
        decompressTo: size,
        cancel: abort.future,
      );
    } catch (_) {
      if (abort.isCompleted) throw http.RequestAbortedException(feed);
      rethrow;
    } finally {
      _requests.remove(abort);
    }
  }
}

Future<void> _compressFrames(
  File file,
  List<ContentChunk> chunks,
  String executable,
) async {
  final output = File('${file.path}.zst');
  await output.create(exclusive: true);
  // Only clean up a file this invocation successfully created. A failed
  // encoder must not leave a partial sidecar blocking the next attempt.
  try {
    final source = await file.open();
    try {
      final sink = await output.open(mode: FileMode.write);
      try {
        for (int i = 0; i < chunks.length; i++) {
          final chunk = chunks[i];
          final bytes = await source.read(chunk.size);
          _require(
            sha256.convert(bytes).toString() == chunk.digest,
            'Input changed',
          );
          final compressed = await _zstd(executable, bytes);
          await sink.writeFrom(compressed);
          chunks[i] = ContentChunk(
            chunk.size,
            chunk.digest,
            compressed.length,
            sha256.convert(compressed).toString(),
          );
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
    } finally {
      await source.close();
    }
  } catch (_) {
    try {
      await output.delete();
    } on FileSystemException {
      // Preserve the encoding error when storage is no longer writable.
    }
    rethrow;
  }
}

/// Accesses compressed transfer metadata on an installer.
extension ZstdInstaller on Artifact {
  /// Whether each content range includes a compressed frame.
  bool get hasZstd => chunks.isNotEmpty && chunks.first.frameSize != null;

  /// Checks every frame and rejects missing or trailing data.
  Future<void> verifySidecar(File file) async {
    _require(
      hasZstd &&
          await FileSystemEntity.type(file.path, followLinks: false) ==
              FileSystemEntityType.file,
      'Missing sidecar',
    );
    final source = await file.open();
    try {
      for (final c in chunks) {
        final bytes = await source.read(c.frameSize!);
        _require(
          bytes.length == c.frameSize &&
              sha256.convert(bytes).toString() == c.frameDigest,
          'Invalid compressed data',
        );
      }
      _require(
        await source.position() == await source.length(),
        'Trailing bytes',
      );
    } finally {
      await source.close();
    }
  }
}
