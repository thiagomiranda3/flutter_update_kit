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

Future<void> main() async {
  final root = await Directory.systemTemp.createTemp('chunk-latency-');
  final key = await Ed25519().newKeyPair();
  const size = ContentChunk.maximum;
  const count = 8;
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
    cacheBytes: data.length,
    parallelism: 4,
  );
  try {
    for (var i = 0; i < 5; i++) {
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
      if (requests != 1) throw StateError('Expected exactly one network fill');
      stdout.writeln(
        jsonEncode({
          'pass': i,
          'bytes': data.length,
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
