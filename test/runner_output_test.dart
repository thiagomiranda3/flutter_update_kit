// Differential runner decoding across input, output and source page boundaries.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/aot_delta.dart';

void main() {
  final random = Random(829);
  Uint8List bytes(int count) =>
      Uint8List.fromList(List.generate(count, (_) => random.nextInt(256)));
  const window = 256 * 1024;
  final original = bytes(window * 3 + 199);
  late File source, destination;
  setUp(() async {
    final root = await Directory.systemTemp.createTemp('runner-decoder-');
    addTearDown(() => root.delete(recursive: true));
    source = await File('${root.path}/source').writeAsBytes(original);
    destination = File('${root.path}/result');
  });

  Uint8List restore(
    Uint8List stream,
    String codec,
    int size, [
    int offset = 0,
  ]) {
    final payload = Uint8List.fromList(ZLibEncoder(raw: true).convert(stream));
    final input = source.openSync();
    final output = destination.openSync(mode: FileMode.write);
    try {
      writeRunnerImage(input, output, payload, codec, size, offset);
    } finally {
      input.closeSync();
      output.closeSync();
    }
    return destination.readAsBytesSync();
  }

  test('full images and shifted suffixes span multiple windows', () {
    for (final (codec, size, split) in [
      ('full', window * 2 + 31, 0),
      ('xor', original.length + 201, original.length + 201),
      ('shift', original.length + 401, window - 33),
      ('shift', original.length - 159, window + 7),
      ('shift', original.length + 77, 0),
    ]) {
      final next = bytes(size);
      final delta = Uint8List.fromList(next);
      if (codec != 'full') {
        for (var i = 0; i < size; i++) {
          final at = i < split ? i : i - size + original.length;
          if (at >= 0 && at < original.length && (i < split || at >= split)) {
            delta[i] ^= original[at];
          }
        }
      }
      expect(
        sha256.convert(restore(delta, codec, size, split)),
        sha256.convert(next),
      );
    }
  });

  test(
    'relocated sources cross page boundaries, wrap, evict and include literals',
    () {
      const size = window * 4 + 711;
      final residual = bytes(blockStreamSize(size));
      final view = ByteData.sublistView(residual);
      for (var i = 0; i < size; i += 1024) {
        final n = i ~/ 1024;
        view.setUint32(
          n * 4,
          n % 7 == 0 ? 0xffffffff : ((n % 11 + 1) * 65536 - 19),
        );
      }
      final next = decodeAotBlocks(
        original,
        Uint8List.fromList(residual),
        size,
      );
      expect(
        sha256.convert(restore(residual, 'blocks', size)),
        sha256.convert(next),
      );
      expect(
        sha256.convert(source.readAsBytesSync()),
        sha256.convert(original),
      );
    },
  );

  test('reject size mismatches and references outside the verified source', () {
    const size = window + 1;
    for (final length in [size - 1, size + 1]) {
      expect(
        () => restore(Uint8List(length), 'full', size),
        throwsFormatException,
      );
    }
    final residual = Uint8List(blockStreamSize(size));
    ByteData.sublistView(residual)
        .setUint32(4 * (window ~/ 1024), original.length);
    expect(() => restore(residual, 'blocks', size), throwsFormatException);
    expect(() => restore(Uint8List(2), 'blocks', size), throwsFormatException);
  });
}
