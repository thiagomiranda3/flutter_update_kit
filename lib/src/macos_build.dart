// Publisher-only comparison of trusted, ad hoc signed Xcode builds. Never
// modifies files. Runtime digests still use the exact installed bytes.
import 'dart:io';
import 'dart:typed_data';

/// Xcode re-seals the outer executable when the App framework changes.
/// The native asset linker can also generate a fresh LC_UUID. Require both
/// signatures to verify and compare all other bytes including entitlements.
bool sameMacBuild(File left, File right, {required bool runner}) {
  final a = left.readAsBytesSync();
  final b = right.readAsBytesSync();
  if (a.length != b.length || a.length < 32) return false;
  final view = ByteData.sublistView(a);
  int big(int offset) => view.getUint32(offset);
  int little(int offset) => view.getUint32(offset, Endian.little);
  final metadata = <(int, int)>[];

  bool slice(int start, int length) {
    if (length < 32 ||
        start + length > a.length ||
        little(start) != 0xfeedfacf) {
      return false;
    }
    var command = start + 32;
    final end = command + little(start + 20);
    if (end > start + length) return false;
    int? signature;
    int? uuid;
    for (var i = 0; i < little(start + 16); i++) {
      final type = little(command);
      final size = little(command + 4);
      if (size < 8 || command + size > end) return false;
      if (type == 0x1b && size == 24) uuid = command + 8;
      if (type == 0x1d && size == 16) signature = start + little(command + 8);
      command += size;
    }
    if (command != end ||
        signature == null ||
        signature < end ||
        big(signature) != 0xfade0cc0 ||
        big(signature + 12) != 0) {
      return false;
    }
    final directory = signature + big(signature + 16);
    final directoryEnd = directory + big(directory + 4);
    if (big(directory) != 0xfade0c02 ||
        directoryEnd > start + length ||
        big(directory + 12) != 2 ||
        a[directory + 36] != 32 ||
        a[directory + 37] != 2 ||
        big(directory + 24) < 3) {
      return false;
    }
    final firstPage = directory + big(directory + 16);
    if (firstPage - 96 < directory + 44 || firstPage + 32 > directoryEnd) {
      return false;
    }
    if (runner) {
      // CSSLOT_RESOURCEDIR, the hash of the outer CodeResources file.
      metadata.add((firstPage - 96, firstPage - 64));
    } else {
      if (uuid == null || uuid + 16 > start + 4096) return false;
      metadata.add((uuid, uuid + 16));
      metadata.add((firstPage, firstPage + 32));
    }
    return true;
  }

  try {
    if (big(0) == 0xcafebabe) {
      final count = big(4);
      if (count < 1 || count > 8) return false;
      for (var i = 0; i < count; i++) {
        if (!slice(big(16 + 20 * i), big(20 + 20 * i))) return false;
      }
    } else if (!slice(0, a.length)) {
      return false;
    }
  } on RangeError {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i] && !metadata.any((r) => r.$1 <= i && i < r.$2)) {
      return false;
    }
  }
  return true;
}
