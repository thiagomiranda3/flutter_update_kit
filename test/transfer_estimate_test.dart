// Compare aligned ranges, shared FastCDC chunks and frame costs offline.
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

void main() {
  test(
    'estimate groups adjacent misses, repeated seed hits and a short tail',
    () async {
      final dir = await Directory.systemTemp.createTemp('estimate-');
      addTearDown(() => dir.delete(recursive: true));
      final seed = await File('${dir.path}/old.exe')
          .writeAsBytes(Uint8List(Artifact.blockSize));
      final hash = (await sha256.bind(seed.openRead()).first).toString();
      final blocks = [hash, 'a' * 64, 'b' * 64, hash, 'c' * 64];
      final asset = Artifact(
        'new.exe',
        Artifact.blockSize * 4 + 7,
        'd' * 64,
        blocks: blocks,
      );
      expect(await asset.estimateTransfer(), (
        bytes: asset.size,
        requests: 1,
        differential: false,
      ));
      expect(await asset.estimateTransfer(reuseFrom: seed), (
        bytes: Artifact.blockSize * 2 + 7,
        requests: 2,
        differential: true,
      ));
      final identical = await Artifact.fromFile(seed, differential: true);
      expect(await identical.estimateTransfer(reuseFrom: seed), (
        bytes: 0,
        requests: 0,
        differential: true,
      ));
    },
  );

  test(
    'estimates FastCDC from the old file and accounts for repeated frames',
    () async {
      final dir = await Directory.systemTemp.createTemp('estimate-');
      addTearDown(() => dir.delete(recursive: true));
      const size = ContentChunk.minimum;
      final data = Uint8List(size);
      final seed = await File('${dir.path}/old.exe').writeAsBytes(data);
      final first = ContentChunk(
        size,
        sha256.convert(data).toString(),
        24,
        'd' * 64,
      );
      final second = ContentChunk(size, 'a' * 64, 1000, 'e' * 64);
      final asset = Artifact(
        'new.exe',
        size * 3,
        'b' * 64,
        chunks: [first, second, second],
      );
      expect(await asset.estimateTransfer(), (
        bytes: size * 2,
        requests: 2,
        differential: true,
      ));
      expect(await asset.estimateTransfer(reuseFrom: seed), (
        bytes: size,
        requests: 1,
        differential: true,
      ));
      expect(await asset.estimateTransfer(useZstd: true, reuseFrom: seed), (
        bytes: 1000,
        requests: 1,
        differential: true,
      ));
      final tinySaving = Artifact(
        'new.exe',
        size,
        'f' * 64,
        chunks: [ContentChunk(size, 'f' * 64, size - 100, 'e' * 64)],
      );
      expect(await tinySaving.estimateTransfer(useZstd: true), (
        bytes: size,
        requests: 1,
        differential: false,
      ));
    },
  );
}
