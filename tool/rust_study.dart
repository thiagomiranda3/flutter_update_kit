// AOT release experiment only. Compare the same worker, I/O and digest
// loop, replacing only boundary selection with a bounded Rust FFI call.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/file_read.dart';
import 'package:http/http.dart' as http;

const _max = ContentChunk.maximum;
final _gear = Uint32List.fromList(
  List.generate(
    256,
    (i) => sha256.convert([i]).bytes.take(4).fold<int>(0, (a, b) => a << 8 | b),
  ),
);

int _dartCut(Uint8List data, int size) {
  var cut = min(ContentChunk.minimum, size), hash = 0;
  while (cut < size) {
    final mask = cut < ContentChunk.normal ? 0x1fffff : 0x7ffff;
    hash = ((hash << 1) + _gear[data[cut++]]) & 0xffffffff;
    if ((hash & mask) == 0) break;
  }
  return cut;
}

final class _Native {
  final DynamicLibrary library;
  late final _allocate = library
      .lookupFunction<Pointer<Uint32> Function(), Pointer<Uint32> Function()>(
        'study_buffer',
      );
  late final _free = library
      .lookupFunction<
        Void Function(Pointer<Uint32>),
        void Function(Pointer<Uint32>)
      >('study_free');
  late final _cut = library
      .lookupFunction<
        UintPtr Function(Pointer<Uint32>, UintPtr),
        int Function(Pointer<Uint32>, int)
      >('study_cut');
  late final Pointer<Uint32> _buffer;
  late final Uint8List data;

  _Native(String path) : library = DynamicLibrary.open(path) {
    _buffer = _allocate();
    if (_buffer == nullptr) throw StateError('Rust allocation failed');
    try {
      _buffer.asTypedList(256).setAll(0, _gear);
      data = (_buffer + 256).cast<Uint8>().asTypedList(_max);
      if (_cut(_buffer, _max + 1) != 0) throw StateError('Unchecked length');
    } catch (_) {
      close();
      rethrow;
    }
  }

  int cut(int size) => _cut(_buffer, size);
  void close() {
    _free(_buffer);
    library.close();
  }
}

typedef _Sample = ({String map, int processing, int boundaries});

FileRead<_Sample> _task(
  String path,
  String? lib,
  SendPort ready,
  bool cancel,
) => (check) async {
  final file = await File(path).open();
  _Native? native;
  try {
    if (lib != null) native = _Native(lib);
    final buffer = native?.data ?? Uint8List(_max);
    final length = await file.length();
    if (length == 0 || length > 128 << 20) {
      throw const FormatException('Use 1 byte to 128 MiB');
    }
    if (!cancel) ready.send(null);
    final clock = Stopwatch()..start(), finder = Stopwatch();
    final chunks = <List<Object>>[];
    var available = 0, start = 0;
    while (start < length) {
      final size = min(_max, length - start);
      while (available < size) {
        final n = await file.readInto(buffer, available, size);
        check();
        if (n == 0) throw const FileSystemException('Fixture changed');
        available += n;
      }
      finder.start();
      final cut = native?.cut(size) ?? _dartCut(buffer, size);
      finder.stop();
      if (cut < min(ContentChunk.minimum, size) || cut > size) {
        throw StateError('Invalid cut');
      }
      chunks.add([
        cut,
        sha256.convert(Uint8List.sublistView(buffer, 0, cut)).toString(),
      ]);
      if (cancel && start == 0) {
        ready.send(null);
        // Give the caller a cancellation checkpoint after a real native call.
        await Future<void>.delayed(const Duration(milliseconds: 10));
        check();
      }
      start += cut;
      available -= cut;
      if (available > 0) buffer.setRange(0, available, buffer, cut);
    }
    return (
      map: jsonEncode(chunks),
      processing: clock.elapsedMicroseconds,
      boundaries: finder.elapsedMicroseconds,
    );
  } finally {
    native?.close();
    await file.close();
  }
};

Map<String, int> _stats(List<int> values) {
  values.sort();
  return {
    'median': values[(values.length - 1) ~/ 2],
    'p95': values[(values.length * 0.95).ceil() - 1],
    'max': values.last,
  };
}

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.length > 2) {
    throw ArgumentError('rust_study FIXTURE [TRUSTED_CDYLIB]');
  }
  final source = File(args.first);
  final size = await source.length();
  if (size < 1 || size > 128 << 20) {
    throw const FormatException('Use 1 byte to 128 MiB');
  }
  final lib = args.length == 2 ? File(args.last).absolute.path : null;
  final expected = jsonEncode(
    (await ContentChunk.scan(source)).map((c) => c.toJson()).toList(),
  );
  final startup = <int>[],
      processing = <int>[],
      finder = <int>[],
      gaps = <int>[],
      total = <int>[];
  var stalls = 0;
  for (var round = -2; round < 25; round++) {
    final abort = Completer<void>(), port = ReceivePort();
    final cancel = round == -2;
    final clock = Stopwatch()..start();
    var last = 0, maxGap = 0;
    void sample() {
      final now = clock.elapsedMicroseconds;
      maxGap = max(maxGap, now - last);
      if (round >= 0 && now - last > 16667) stalls++;
      last = now;
    }

    final ticker = Timer.periodic(
      const Duration(milliseconds: 2),
      (_) => sample(),
    );
    final ready = Completer<int>();
    port.listen((_) {
      if (cancel) abort.complete();
      ready.complete(clock.elapsedMicroseconds);
    });
    try {
      final result = await runFileRead(
        _task(source.path, lib, port.sendPort, cancel),
        abort,
      );
      sample();
      final elapsed = clock.elapsedMicroseconds;
      if (cancel || result.map != expected) {
        throw StateError('Cancellation or map mismatch');
      }
      if (round >= 0) {
        startup.add(await ready.future);
        processing.add(result.processing);
        finder.add(result.boundaries);
        total.add(elapsed);
        gaps.add(maxGap);
      }
    } on http.RequestAbortedException {
      if (!cancel) rethrow;
    } finally {
      ticker.cancel();
      port.close();
    }
  }
  stdout.writeln(
    jsonEncode({
      'mode': lib == null ? 'dart' : 'rust',
      'bytes': await source.length(),
      'samples': total.length,
      'mapSha256': sha256.convert(utf8.encode(expected)).toString(),
      'startupUs': _stats(startup),
      'processingUs': _stats(processing),
      'boundaryUs': _stats(finder),
      'workerUs': _stats(total),
      'largestTimerGapUs': _stats(gaps),
      'gapsOver16667Us': stalls,
      'peakRss': ProcessInfo.maxRss,
    }),
  );
}
