// Codec boundary cases and partial final blocks. No executable fixture needed.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/aot_delta.dart';

void main() {
  test('non-aligned block tails and mixed literals round trip with measured overhead', () {
    final random = Random(34);
    final old = Uint8List.fromList(
      List.generate(65537, (_) => random.nextInt(256)),
    );
    for (final extra in [0, 1, 1023, 1024, 1025]) {
      final next = Uint8List.fromList([
        ...old.getRange(16384, 32768),
        ...old.getRange(0, 16384),
        ...old.getRange(32768, 65536),
        ...List.generate(extra, (_) => random.nextInt(256)),
      ]);
      final samples = <String, int>{};
      final patch = encodeAot(
        old,
        next,
        adaptive: true,
        extraHeaderBytes: 8,
        onSample: (kind, count) =>
            samples[kind] = count + (kind == 'xor' ? 0 : 8),
      );
      expect(patch.kind, 'blocks');
      expect(patch.bytes.length + 8, samples.values.reduce(min));
      final stream = Uint8List.fromList(
        ZLibDecoder(raw: true).convert(patch.bytes),
      );
      expect(decodeAotBlocks(old, stream, next.length), next);
    }
  });
  test(
    'byte-aligned relocations survive different insertion and deletion offsets',
    () {
      final rng = Random(7);
      final old = Uint8List.fromList(
        List.generate(256 * 1024, (_) => rng.nextInt(256)),
      );
      // The target length is unchanged. No global suffix shift can encode it.
      final next = Uint8List.fromList([
        ...old.take(16384),
        17,
        ...old.getRange(16384, 131072),
        ...old.getRange(131074, old.length),
        21,
      ]);
      final patch = encodeAot(old, next, adaptive: true);
      expect(patch.kind, 'blocks');
      expect(patch.bytes.length, lessThan(next.length ~/ 20));
      final stream = Uint8List.fromList(
        ZLibDecoder(raw: true).convert(patch.bytes),
      );
      expect(decodeAotBlocks(old, stream, next.length), next);
    },
  );
  test(
    'rejects malformed source offsets, truncated tables and surplus bytes',
    () {
      final base = Uint8List(1024);
      for (final size in [0, 1, 1024, 1025]) {
        final payload = Uint8List(blockStreamSize(size));
        if (size > 0) ByteData.sublistView(payload).setUint32(0, 0xfffffffe);
        expect(
          () => decodeAotBlocks(base, payload, size),
          throwsFormatException,
        );
        expect(
          () => decodeAotBlocks(base, Uint8List(payload.length + 1), size),
          throwsFormatException,
        );
        if (size > 0) {
          expect(
            () => decodeAotBlocks(base, Uint8List(payload.length - 1), size),
            throwsFormatException,
          );
        }
      }
    },
  );
}
