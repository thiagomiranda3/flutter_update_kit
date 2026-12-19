// Compare signed map reuse after prefix insertion. This measures missing
// bytes on deterministic synthetic data, excluding transport overhead.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_update_kit/flutter_update_kit.dart';

Future<void> main() async {
  final root = await Directory.systemTemp.createTemp('kit-compare-');
  try {
    final source = File('${root.path}/before.exe');
    final next = File('${root.path}/after.exe');
    final random = Random(59);
    final bytes = Uint8List(24 * 1024 * 1024);
    for (int i = 0; i < bytes.length; i++) {
      bytes[i] = random.nextInt(256);
    }
    await source.writeAsBytes(bytes);
    final sink = next.openWrite()
      ..add([9, 2, 1])
      ..add(bytes);
    await sink.close();
    for (final cdc in [false, true]) {
      final a = await Artifact.fromFile(
        source,
        differential: true,
        fastCdc: cdc,
      );
      final b = await Artifact.fromFile(next, differential: true, fastCdc: cdc);
      final hashes = {...a.blocks, ...a.chunks.map((c) => c.digest)};
      var reused = 0;
      for (final chunk in b.chunks) {
        if (hashes.contains(chunk.digest)) reused += chunk.size;
      }
      for (final e in b.blocks.indexed) {
        if (hashes.contains(e.$2)) {
          reused += min(Artifact.blockSize, b.size - e.$1 * Artifact.blockSize);
        }
      }
      stdout.writeln(
        'cdc=$cdc size=${b.size} reused=$reused missing=${b.size - reused}',
      );
    }
  } finally {
    await root.delete(recursive: true);
  }
}
