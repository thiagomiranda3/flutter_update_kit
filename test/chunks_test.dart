// A shifted file must converge again at content-dependent boundaries.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

void main() {
  test('FastCDC reuses shifted bytes and covers every input byte', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/app.exe');
    final rng = Random(59);
    final data = Uint8List(9 * 1024 * 1024 + 12);
    for (int i = 0; i < data.length; i++) {
      data[i] = rng.nextInt(256);
    }
    await file.writeAsBytes(data);
    final before = await Artifact.fromFile(file, fastCdc: true);
    expect(before.chunks.length, greaterThan(3));
    int offset = 0;
    for (final c in before.chunks) {
      expect(
        c.digest,
        sha256
            .convert(Uint8List.sublistView(data, offset, offset + c.size))
            .toString(),
      );
      offset += c.size;
    }
    expect(offset, data.length);
    final sink = file.openWrite()
      ..add([1, 2, 3])
      ..add(data);
    await sink.close();
    final after = await Artifact.fromFile(file, fastCdc: true);
    final original = before.chunks.map((c) => c.digest).toSet();
    final common = after.chunks
        .where((c) => original.contains(c.digest))
        .fold<int>(0, (a, b) => a + b.size);
    expect(common, greaterThan(data.length ~/ 2));
    expect(
      () => Artifact(
        'x.exe',
        data.length - 1,
        before.digest,
        chunks: before.chunks,
      ),
      throwsFormatException,
    );
  });
}
