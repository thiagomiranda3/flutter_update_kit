// The publisher may tolerate two kinds of build metadata drift only.
// Exercise parser bounds with synthetic records. The pilot verifies real
// signatures and both Mach-O slices with codesign on macOS.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/macos_build.dart';

Uint8List _fixture() {
  final data = ByteData(512);
  void word(int offset, int value) =>
      data.setUint32(offset, value, Endian.little);
  word(0, 0xfeedfacf);
  word(16, 2);
  word(20, 40);
  word(32, 0x1b);
  word(36, 24);
  word(56, 0x1d);
  word(60, 16);
  word(64, 128);
  word(68, 384);
  data.setUint32(128, 0xfade0cc0);
  data.setUint32(144, 32);
  data.setUint32(160, 0xfade0c02);
  data.setUint32(164, 320);
  data.setUint32(172, 2);
  data.setUint32(176, 224);
  data.setUint32(184, 3);
  data.setUint8(196, 32);
  data.setUint8(197, 2);
  return data.buffer.asUint8List();
}

void main() {
  late Directory temp;
  setUp(() {
    temp = Directory.systemTemp.createTempSync();
    addTearDown(() => temp.deleteSync(recursive: true));
  });
  bool compare(Uint8List a, Uint8List b, {bool runner = false}) => sameMacBuild(
    File('${temp.path}/old')..writeAsBytesSync(a),
    File('${temp.path}/new')..writeAsBytesSync(b),
    runner: runner,
  );

  test(
    'allow UUID variation only for native assets and seal only for runner',
    () {
      final a = _fixture();
      final b = _fixture();
      b[40] ^= 1;
      b[384] ^= 1;
      expect(compare(a, b), isTrue);
      expect(compare(a, b, runner: true), isFalse);
      b[80] ^= 1;
      expect(compare(a, b), isFalse);
      final c = _fixture();
      c[288] ^= 1;
      expect(compare(a, c, runner: true), isTrue);
      expect(compare(a, c), isFalse);
      c[80] ^= 1;
      expect(compare(a, c, runner: true), isFalse);
    },
  );

  test('malformed offsets and unsupported formats fail closed', () {
    for (final offset in [0, 20, 36, 64, 144, 172, 197]) {
      final data = _fixture();
      data[offset] = 255;
      expect(compare(data, data), isFalse, reason: 'offset $offset');
    }
    expect(compare(_fixture(), Uint8List(10)), isFalse);
  });
}
