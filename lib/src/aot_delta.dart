// Prefer a full compressed image if code relocation makes an XOR delta larger.
import 'dart:io';
import 'dart:typed_data';

/// Encodes a signed payload candidate. Only the publisher chooses the codec.
({Uint8List bytes, String kind, int offset}) encodeAot(
  Uint8List base,
  Uint8List next, {
  required bool adaptive,
  int extraHeaderBytes = 0,
}) {
  final encoder = ZLibEncoder(raw: true, level: 9);
  Uint8List difference(int offset) {
    final delta = Uint8List.fromList(next);
    for (var i = 0; i < delta.length; i++) {
      final index = i < offset ? i : i - (next.length - base.length);
      if (index >= 0 &&
          index < base.length &&
          (i < offset || index >= offset)) {
        delta[i] ^= base[index];
      }
    }
    return Uint8List.fromList(encoder.convert(delta));
  }

  var result = (
    bytes: difference(next.length),
    kind: 'xor',
    offset: next.length,
  );
  if (adaptive) {
    if (next.length != base.length) {
      var common = 0;
      while (common < next.length &&
          common < base.length &&
          base[common] == next[common]) {
        common++;
      }
      final shifted = difference(common);
      if (shifted.length + extraHeaderBytes < result.bytes.length) {
        result = (bytes: shifted, kind: 'shift', offset: common);
      }
    }
    final full = encoder.convert(next);
    if (full.length + (result.kind == 'xor' ? extraHeaderBytes : 0) <
        result.bytes.length) {
      result = (bytes: Uint8List.fromList(full), kind: 'full', offset: 0);
    }
  }
  return result;
}
