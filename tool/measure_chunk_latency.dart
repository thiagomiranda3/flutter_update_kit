// Measure main-isolate timer gaps during authenticated cache reuse.
// Use a compiled CLI for comparisons. This is not a UI frame benchmark.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Future<void> main(List<String> args) async {
  if (args.isNotEmpty && (args.length != 1 || args.single != '--small-cache')) {
    throw ArgumentError('measure_chunk_latency [--small-cache]');
  }
  final small = args.isNotEmpty;
  final root = await Directory.systemTemp.createTemp('chunk-latency-');
  final key = await Ed25519().newKeyPair();
  final size = small ? ContentChunk.minimum : ContentChunk.maximum;
  final count = 32 * 1024 * 1024 ~/ size;
  final capacity = small ? 4 * 1024 * 1024 : size * count;
  final data = Uint8List(size * count);
  final chunks = <ContentChunk>[];
  for (var index = 0; index < count; index++) {
    final part = Uint8List.sublistView(data, index * size, (index + 1) * size);
    part.fillRange(0, part.length, index);
    chunks.add(ContentChunk(size, sha256.convert(part).toString()));
  }
  final asset = Artifact(
    'app.AppImage',
    data.length,
    sha256.convert(data).toString(),
    chunks: chunks,
  );
  var requests = 0;
  late String feed;
  final transport = MockClient((request) async {
    if (request.url.path == '/feed.json') return http.Response(feed, 200);
    requests++;
    return http.Response.bytes(data, 200);
  });
  final kit = UpdateKit(
    app: 'latency',
    target: 'linux-x64',
    channel: 'stable',
    current: '1.0.0',
    abi: 'A',
    storage: root,
    publicKey: base64Encode((await key.extractPublicKey()).bytes),
    feed: Uri.https('kit.invalid', '/feed.json'),
    client: transport,
    cacheBytes: capacity,
    parallelism: 4,
  );
  try {
    for (var i = 0; i < 5; i++) {
      if (small) await kit.clearDownloadCache(includeSharedChunks: true);
      feed = await Release(
        app: 'latency',
        channel: 'stable',
        target: 'linux-x64',
        version: '1.1.$i',
        installer: asset,
      ).sign(key);
      final offer = (await kit.check())!;
      final watch = Stopwatch()..start();
      int previous = 0, maximum = 0, stalls = 0;
      void sample() {
        final now = watch.elapsedMicroseconds;
        maximum = max(maximum, now - previous);
        if (now - previous > 16667) stalls++;
        previous = now;
      }

      final timer = Timer.periodic(
        const Duration(milliseconds: 2),
        (_) => sample(),
      );
      try {
        await kit.download(offer);
      } finally {
        timer.cancel();
        sample();
      }
      watch.stop();
      if (requests != (small ? i + 1 : 1)) {
        throw StateError('Unexpected number of network fills');
      }
      final usage = await kit.downloadCacheUsage(includeSharedChunks: true);
      if (usage.chunkBytes != capacity ||
          usage.chunkFiles != capacity ~/ size) {
        throw StateError('Unexpected cache size');
      }
      stdout.writeln(
        jsonEncode({
          'pass': i,
          'bytes': data.length,
          'cacheBytes': usage.chunkBytes,
          'cacheFiles': usage.chunkFiles,
          'elapsedUs': watch.elapsedMicroseconds,
          'longGaps': stalls,
          'maxGapUs': maximum,
          'peakRss': ProcessInfo.maxRss,
        }),
      );
    }
  } finally {
    kit.dispose();
    transport.close();
    await root.delete(recursive: true);
  }
}
