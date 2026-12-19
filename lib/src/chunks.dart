// Versioned FastCDC variant. Gear boundaries are independent of I/O buffer
// sizes. SHA-256 authenticates each chunk and the final assembled artifact.
part of '../flutter_update_kit.dart';

class ContentChunk {
  final int size;
  final String digest;
  static const minimum = 256 * 1024;
  static const normal = 1024 * 1024;
  static const maximum = 4 * normal;

  ContentChunk(this.size, this.digest) {
    _require(
      size > 0 && size <= maximum && _digest.hasMatch(digest),
      'Bad content chunk',
    );
  }
  List<Object> toJson() => [size, digest];

  static final _gear = List<int>.generate(256, (i) {
    final bytes = sha256.convert([i]).bytes;
    return bytes.take(4).fold<int>(0, (a, b) => (a << 8) | b);
  });

  static Future<List<ContentChunk>> scan(File file) async {
    final path = file.path;
    return Isolate.run(() => _scan(path));
  }

  static List<ContentChunk> _scan(String path) {
    final input = File(path).openSync();
    final chunks = <ContentChunk>[];
    final buffer = Uint8List(maximum);
    int start = 0;
    try {
      final length = input.lengthSync();
      _require(length <= _installerLimit, 'Oversized input');
      int available = 0;
      while (start < length) {
        final end = min(maximum, length - start);
        while (available < end) {
          final n = input.readIntoSync(buffer, available, end);
          if (n == 0) throw const FileSystemException('Input changed');
          available += n;
        }
        int hash = 0, cut = min(minimum, end);
        while (cut < end) {
          final mask = cut < normal ? 0x1fffff : 0x7ffff;
          hash = ((hash << 1) + _gear[buffer[cut++]]) & 0xffffffff;
          if ((hash & mask) == 0) break;
        }
        chunks.add(
          ContentChunk(
            cut,
            sha256.convert(Uint8List.sublistView(buffer, 0, cut)).toString(),
          ),
        );
        start += cut;
        available -= cut;
        if (available > 0) buffer.setRange(0, available, buffer, cut);
      }
      return chunks;
    } finally {
      input.closeSync();
    }
  }
}
