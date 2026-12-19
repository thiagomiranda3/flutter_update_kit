// Measure candidates on the same two local images without signing or loading.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_update_kit/src/aot_delta.dart';

Future<Uint8List> _image(String name) async {
  final file = File(name);
  if (await FileSystemEntity.type(name, followLinks: false) !=
          FileSystemEntityType.file ||
      await file.length() <= 0 ||
      await file.length() > 128 * 1024 * 1024) {
    throw const FormatException('Expected regular images up to 128 MiB');
  }
  return file.readAsBytes();
}

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    throw ArgumentError('compare_aot ORIGINAL_IMAGE NEXT_IMAGE');
  }
  final old = await _image(args.first);
  final next = await _image(args.last);
  final samples = <String, int>{};
  final clock = Stopwatch()..start();
  final result = encodeAot(
    old,
    next,
    adaptive: true,
    extraHeaderBytes: 8,
    onSample: (name, bytes) =>
        samples[name] = bytes + (name == 'xor' ? 248 : 256),
  );
  clock.stop();
  final peak = ProcessInfo.maxRss;
  final stream = Uint8List.fromList(
    ZLibDecoder(raw: true).convert(result.bytes),
  );
  final output = result.kind == 'blocks'
      ? decodeAotBlocks(old, stream, next.length)
      : stream;
  if (result.kind == 'xor' || result.kind == 'shift') {
    for (int i = 0; i < output.length; i++) {
      final index = i < result.offset ? i : i - (next.length - old.length);
      if (index >= 0 &&
          index < old.length &&
          (i < result.offset || index >= result.offset)) {
        output[i] ^= old[index];
      }
    }
  }
  if (sha256.convert(output) != sha256.convert(next)) {
    throw StateError('Decoded bytes differ from target');
  }
  final chosen = samples[result.kind]!;
  if (samples.values.any((v) => v < chosen)) {
    throw StateError('Suboptimal selection');
  }
  stdout.writeln(
    jsonEncode({
      'baseBytes': old.length,
      'targetBytes': next.length,
      'macWireBytes': samples,
      'codec': result.kind,
      'savedVsFullBytes': samples['full']! - chosen,
      'encoderMs': clock.elapsedMilliseconds,
      'processPeakRssAtEncodeBytes': peak,
      'roundTrip': true,
    }),
  );
}
