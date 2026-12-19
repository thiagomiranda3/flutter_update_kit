// Prefer a full compressed image if code relocation makes an XOR delta larger.
import 'dart:io';
import 'dart:math' show min;
import 'dart:typed_data';

/// Encodes a signed payload candidate. Only the publisher chooses the codec.
({Uint8List bytes, String kind, int offset}) encodeAot(
  Uint8List base,
  Uint8List next, {
  required bool adaptive,
  int extraHeaderBytes = 0,
  bool blocks = true,
  void Function(String codec, int compressedBytes)? onSample,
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
  onSample?.call('xor', result.bytes.length);
  if (adaptive) {
    if (next.length != base.length) {
      var common = 0;
      while (common < next.length &&
          common < base.length &&
          base[common] == next[common]) {
        common++;
      }
      final shifted = difference(common);
      onSample?.call('shift', shifted.length);
      if (shifted.length + extraHeaderBytes < result.bytes.length) {
        result = (bytes: shifted, kind: 'shift', offset: common);
      }
    }
    if (blocks && next.length >= 4096 && base.length >= 4096) {
      final moved = encoder.convert(_relocated(base, next));
      onSample?.call('blocks', moved.length);
      if (moved.length + (result.kind == 'xor' ? extraHeaderBytes : 0) <
          result.bytes.length) {
        result = (bytes: Uint8List.fromList(moved), kind: 'blocks', offset: 0);
      }
    }
    final full = encoder.convert(next);
    onSample?.call('full', full.length);
    if (full.length + (result.kind == 'xor' ? extraHeaderBytes : 0) <
        result.bytes.length) {
      result = (bytes: Uint8List.fromList(full), kind: 'full', offset: 0);
    }
  }
  return result;
}

// A fixed-size table makes decoding linear and keeps all source references
// inside the authenticated base. Each row is an absolute byte offset or the
// literal sentinel. The rest of the stream is one XOR residual per output byte.
const _block = 1024;
const _literal = 0xffffffff;

/// Expected inflated size for the block codec, including its source table.
int blockStreamSize(int size) => size + 4 * ((size + _block - 1) ~/ _block);

Uint8List _relocated(Uint8List base, Uint8List next) {
  final old = ByteData.sublistView(base);
  final data = ByteData.sublistView(next);
  final stream = Uint8List(blockStreamSize(next.length));
  final table = ByteData.sublistView(stream);
  final header = stream.length - next.length;
  // Publisher-only candidate index, bounded to 16 MiB even for a large app.
  // Collisions only affect compression. Always compare the referenced bytes.
  final capacity = 1 << (base.length ~/ 8).bitLength.clamp(8, 22);
  final index = Uint32List(capacity);
  int slot(ByteData bytes, int pos) {
    final a = bytes.getUint32(pos, Endian.little);
    final b = bytes.getUint32(pos + 4, Endian.little);
    final m = ((a ^ (b * 31)) * 0x9e3779b1) & 0xffffffff;
    return (m ^ (m >> 16)) & (capacity - 1);
  }

  for (int i = (base.length - 8) & ~15; i >= 0; i -= 16) {
    index[slot(old, i)] = i + 1;
  }
  final votes = <int, int>{};
  var shift = 0;
  for (int pos = 0; pos < next.length; pos += _block) {
    final count = (next.length - pos).clamp(0, _block);
    // Consecutive exact matches need neither votes nor XOR. Uint8List
    // already initializes the residuals to zero.
    final predicted = pos + shift;
    if (count == _block && predicted >= 0 && predicted + count <= base.length) {
      var matched = 0;
      while (matched < count &&
          data.getUint64(pos + matched) == old.getUint64(predicted + matched)) {
        matched += 8;
      }
      if (matched == count) {
        table.setUint32((pos ~/ _block) * 4, predicted);
        continue;
      }
    }
    votes.clear();
    // A single extra byte can move every subsequent anchor off a machine
    // word boundary even if the two signed images have identical lengths.
    for (int j = 0; j + 8 <= count; j++) {
      final candidate = index[slot(data, pos + j)] - 1;
      if (candidate < j ||
          candidate - j + count > base.length ||
          data.getUint64(pos + j) != old.getUint64(candidate)) {
        continue;
      }
      final start = candidate - j;
      votes[start] = (votes[start] ?? 0) + 1;
    }
    var strongest = 0;
    var winner = -1;
    for (final e in votes.entries) {
      if (e.value > strongest) {
        winner = e.key;
        strongest = e.value;
      }
    }
    var best = 0;
    var source = _literal;
    for (final start in [pos + shift, pos, winner]) {
      if (start < 0 || start + count > base.length || start == source) continue;
      var same = 0;
      for (int i = 0; i < count; i += 4) {
        if (next[pos + i] == base[start + i]) same++;
      }
      if (same > best && same * 16 > count) {
        best = same;
        source = start;
        if (same * 4 >= count) break;
      }
    }
    table.setUint32((pos ~/ _block) * 4, source);
    if (source == _literal) {
      stream.setRange(header + pos, header + pos + count, next, pos);
    } else {
      shift = source - pos;
      for (int i = 0; i < count; i++) {
        stream[header + pos + i] = next[pos + i] ^ base[source + i];
      }
    }
  }
  return stream;
}

/// Validates every reference while recovering the output in place.
Uint8List decodeAotBlocks(Uint8List base, Uint8List stream, int size) {
  if (size <= 0 || stream.length != blockStreamSize(size)) {
    throw const FormatException('Invalid AOT block stream');
  }
  final table = ByteData.sublistView(stream);
  final output = Uint8List.sublistView(stream, stream.length - size);
  for (int pos = 0; pos < size; pos += _block) {
    final source = table.getUint32((pos ~/ _block) * 4);
    if (source == _literal) continue;
    final count = (size - pos).clamp(0, _block);
    if (source + count > base.length) {
      throw const FormatException('Invalid AOT source block');
    }
    for (int i = 0; i < count; i++) {
      output[pos + i] ^= base[source + i];
    }
  }
  return output;
}

// Inflate only into a bounded output window. Run on a worker isolate with
// separate handles for a verified base image and a disposable local copy.
class _RunnerOutput implements Sink<List<int>> {
  static const _page = 64 * 1024;
  final RandomAccessFile input, output;
  final String codec;
  final int size, offset, baseSize;
  final Uint8List _buffer = Uint8List(256 * 1024);
  final _pages = <int, Uint8List>{};
  final ByteData _table;
  int _header = 0, _written = 0, _used = 0;

  _RunnerOutput(this.input, this.output, this.codec, this.size, this.offset)
    : baseSize = input.lengthSync(),
      _table = ByteData(codec == 'blocks' ? blockStreamSize(size) - size : 0);

  void _xor(int source, int start, int count) {
    if (source < 0 || source + count > baseSize) {
      throw const FormatException('Invalid AOT source block');
    }
    while (count > 0) {
      final address = source & ~(_page - 1);
      var bytes = _pages[address];
      if (bytes == null) {
        bytes = _pages.length < 8
            ? Uint8List(_page)
            : _pages.remove(_pages.keys.first)!;
        input.setPositionSync(address);
        final length = (baseSize - address).clamp(0, _page);
        var read = 0;
        while (read < length) {
          final n = input.readIntoSync(bytes, read, length);
          if (n == 0) throw const FormatException('Truncated base image');
          read += n;
        }
        _pages[address] = bytes;
      }
      final from = source - address;
      final run = count.clamp(0, _page - from);
      for (var i = 0; i < run; i++) {
        _buffer[start + i] ^= bytes[from + i];
      }
      start += run;
      source += run;
      count -= run;
    }
  }

  void _flush() {
    if (_used == 0) return;
    if (codec == 'blocks') {
      for (int i = 0; i < _used; i += _block) {
        final source = _table.getUint32(((_written + i) ~/ _block) * 4);
        if (source != _literal) _xor(source, i, (_used - i).clamp(0, _block));
      }
    } else if (codec != 'full') {
      // Bytes before the split retain their positions. Any gap at the
      // split consists of literals, then the suffix aligns with the end.
      final prefix = (min(offset, baseSize) - _written).clamp(0, _used);
      if (prefix != 0) _xor(_written, 0, prefix);
      final shift = size - baseSize;
      final suffix = (offset + (shift > 0 ? shift : 0) - _written).clamp(
        0,
        _used,
      );
      if (suffix < _used) {
        _xor(_written + suffix - shift, suffix, _used - suffix);
      }
    }
    output.writeFromSync(_buffer, 0, _used);
    _written += _used;
    _used = 0;
  }

  @override
  void add(List<int> data) {
    if (data.length >
        _table.lengthInBytes - _header + size - _written - _used) {
      throw const FormatException('Oversized AOT output');
    }
    var pos = 0;
    if (_header < _table.lengthInBytes) {
      pos = data.length.clamp(0, _table.lengthInBytes - _header);
      _table.buffer.asUint8List().setRange(_header, _header + pos, data);
      _header += pos;
    }
    while (pos < data.length) {
      final count = (data.length - pos).clamp(0, _buffer.length - _used);
      _buffer.setRange(_used, _used + count, data, pos);
      _used += count;
      pos += count;
      if (_used == _buffer.length) _flush();
    }
  }

  @override
  void close() {
    if (_header != _table.lengthInBytes || _written + _used != size) {
      throw const FormatException('Truncated AOT output');
    }
    _flush();
  }
}

/// Reconstruct a runner in a private copy without holding two complete
/// images in memory. The caller authenticates the inputs and final bundle.
void writeRunnerImage(
  RandomAccessFile input,
  RandomAccessFile output,
  Uint8List payload,
  String codec,
  int size,
  int offset,
) {
  final target = _RunnerOutput(input, output, codec, size, offset);
  final inflate = ZLibDecoder(raw: true).startChunkedConversion(target);
  for (var pos = 0; pos < payload.length; pos += 65536) {
    final end = (pos + 65536).clamp(0, payload.length);
    inflate.add(Uint8List.sublistView(payload, pos, end));
  }
  inflate.close();
  target.close();
  output.flushSync();
}
