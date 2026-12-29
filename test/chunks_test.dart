// A shifted file must converge again at content-dependent boundaries.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

void main() {
  for (final status in [416, 429]) {
    test(
      'range failure $status stops a stalled sibling before recovery',
      () async {
        final dir = await Directory.systemTemp.createTemp();
        addTearDown(() => dir.delete(recursive: true));
        final key = await Ed25519().newKeyPair();
        const size = ContentChunk.minimum;
        final bytes = Uint8List(size * 3)..fillRange(size, size * 2, 1);
        final file = Artifact(
          'app.AppImage',
          bytes.length,
          sha256.convert(bytes).toString(),
          chunks: [
            for (var i = 0; i < 3; i++)
              ContentChunk(
                size,
                sha256
                    .convert(
                      Uint8List.sublistView(bytes, i * size, (i + 1) * size),
                    )
                    .toString(),
              ),
          ],
        );
        final wire = await Release(
          app: 'demo',
          channel: 'stable',
          target: 'linux-x64',
          version: '2.0.0',
          installer: file,
        ).sign(key);
        final listening = Completer<void>();
        final stalled = StreamController<List<int>>(
          onListen: () => listening.complete(),
        );
        addTearDown(() => unawaited(stalled.close()));
        var whole = 0;
        final adapter = MockClient.streaming((request, _) async {
          if (request.url.path == '/feed.json') {
            return http.StreamedResponse(Stream.value(utf8.encode(wire)), 200);
          }
          final range = request.headers['range'];
          if (range == null) {
            expect(stalled.hasListener, isFalse);
            whole++;
            return http.StreamedResponse(Stream.value(bytes), 200);
          }
          if (range.startsWith('bytes=0-')) {
            await listening.future;
            return http.StreamedResponse(const Stream.empty(), status);
          }
          return http.StreamedResponse(
            stalled.stream,
            206,
            headers: {
              'content-range': 'bytes $size-${size * 2 - 1}/${bytes.length}',
            },
          );
        });
        final kit = UpdateKit(
          app: 'demo',
          channel: 'stable',
          target: 'linux-x64',
          current: '1.0.0',
          abi: 'A',
          storage: dir,
          client: adapter,
          feed: Uri.https('example.org', '/feed.json'),
          retries: 0,
          parallelism: 3,
          publicKey: base64Encode((await key.extractPublicKey()).bytes),
        );
        addTearDown(kit.dispose);
        final task = kit
            .download((await kit.check())!)
            .timeout(const Duration(seconds: 5));
        if (status == 416) {
          await task;
          expect(whole, 1);
          expect(kit.lastEvent?.phase, Phase.ready);
        } else {
          await expectLater(task, throwsA(isA<HttpException>()));
          expect(whole, 0);
          expect(kit.lastEvent?.phase, Phase.failed);
        }
        expect(stalled.hasListener, isFalse);
      },
    );
  }

  test('one range has the same digest as the whole artifact', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/small.exe');
    final bytes = Uint8List(ContentChunk.minimum)..last = 17;
    await file.writeAsBytes(bytes);
    final expected = sha256.convert(bytes).toString();
    final fixed = await Artifact.fromFile(file, differential: true);
    final cdc = await Artifact.fromFile(file, fastCdc: true);
    expect(fixed.digest, expected);
    expect(fixed.blocks.single, expected);
    expect(cdc.digest, expected);
    expect(cdc.chunks.single.digest, expected);
  });

  test(
    'fixed blocks cover an exact boundary and a short final range',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/fixed.exe');
      const block = Artifact.blockSize;
      final bytes = Uint8List(2 * block + 7)
        ..[block - 1] = 17
        ..[block] = 51
        ..last = 27;
      for (final size in [2 * block, bytes.length]) {
        final data = Uint8List.sublistView(bytes, 0, size);
        await file.writeAsBytes(data);
        final asset = await Artifact.fromFile(file, differential: true);
        expect(asset.size, size);
        expect(asset.digest, sha256.convert(data).toString());
        expect(asset.blocks, [
          for (var start = 0; start < size; start += block)
            sha256
                .convert(
                  Uint8List.sublistView(data, start, min(start + block, size)),
                )
                .toString(),
        ]);
      }
    },
  );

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
    expect(before.digest, sha256.convert(data).toString());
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
  test(
    'a changed seed after scanning refetches only the damaged range',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final key = await Ed25519().newKeyPair();
      final seed = File('${dir.path}/previous.AppImage');
      final random = Random(59);
      const prefix = ContentChunk.minimum;
      final target = Uint8List(prefix + 9 * 1024 * 1024);
      for (int i = prefix; i < target.length; i++) {
        target[i] = random.nextInt(256);
      }
      await seed.writeAsBytes(Uint8List.sublistView(target, prefix));
      final chunks = await ContentChunk.scan(seed);
      expect(chunks.length, greaterThan(2));
      final artifact = Artifact(
        'app.AppImage',
        target.length,
        sha256.convert(target).toString(),
        chunks: [
          ContentChunk(
            prefix,
            sha256.convert(Uint8List.sublistView(target, 0, prefix)).toString(),
          ),
          ...chunks,
        ],
      );
      final wire = await Release(
        app: 'demo',
        channel: 'stable',
        target: 'linux-x64',
        version: '2.0.0',
        installer: artifact,
      ).sign(key);
      final ranges = <String>[];
      final client = MockClient((request) async {
        if (request.url.path == '/feed.json') return http.Response(wire, 200);
        final range = request.headers['range']!;
        if (ranges.isEmpty) {
          final changed = await seed.readAsBytes();
          changed.last ^= 1;
          await seed.writeAsBytes(changed, flush: true);
        }
        ranges.add(range);
        final [start, end] = range
            .substring(6)
            .split('-')
            .map(int.parse)
            .toList();
        return http.Response.bytes(
          Uint8List.sublistView(target, start, end + 1),
          206,
          headers: {'Content-Range': 'bytes $start-$end/${target.length}'},
        );
      });
      final kit = UpdateKit(
        app: 'demo',
        target: 'linux-x64',
        channel: 'stable',
        current: '1.0.0',
        abi: 'fixture',
        storage: dir,
        publicKey: base64Encode((await key.extractPublicKey()).bytes),
        client: client,
        feed: Uri.https('kit.invalid', '/feed.json'),
        parallelism: 1,
      );
      addTearDown(kit.dispose);
      await kit.download((await kit.check())!, reuseFrom: seed);
      expect((await kit.pendingInstaller())!.version, '2.0.0');
      expect(ranges, [
        'bytes=0-${prefix - 1}',
        'bytes=${target.length - chunks.last.size}-${target.length - 1}',
      ]);
    },
  );

  test('range cost, parallel download, corrupt cache repair and eviction across versions', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final key = await Ed25519().newKeyPair();
    final public = base64Encode((await key.extractPublicKey()).bytes);
    const size = ContentChunk.minimum;
    int inFlight = 0, peak = 0;
    const reserve = 1024 * 1024;
    var available = 100 * reserve;
    final ranges = <String?>[];
    late Uint8List data;
    late String wire;
    final client = MockClient((r) async {
      if (r.url.path.endsWith('json')) return http.Response(wire, 200);
      final range = r.headers['range'];
      ranges.add(range);
      if (range == null) return http.Response.bytes(data, 200);
      final start = int.parse(range.substring(6).split('-').first);
      peak = max(peak, ++inFlight);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      inFlight--;
      return http.Response.bytes(
        Uint8List.sublistView(data, start, start + size),
        206,
        headers: {
          'Content-Range': 'bytes $start-${start + size - 1}/${data.length}',
        },
      );
    });
    final host = UpdateKit(
      app: 'demo',
      channel: 'stable',
      target: 'linux-x64',
      current: '1.0.0',
      abi: 'v1',
      storage: dir,
      publicKey: public,
      client: client,
      feed: Uri.https('example.org', '/feed.json'),
      cacheBytes: 4 * size,
      reserveBytes: reserve,
      freeBytes: (_) async => available,
      parallelism: 2,
    );
    addTearDown(host.dispose);
    Future<void> stage(String version, List<int> values) async {
      ranges.clear();
      data = Uint8List(values.length * size);
      final chunks = <ContentChunk>[];
      for (int i = 0; i < values.length; i++) {
        data.fillRange(i * size, (i + 1) * size, values[i]);
        chunks.add(
          ContentChunk(
            size,
            sha256
                .convert(Uint8List.sublistView(data, i * size, (i + 1) * size))
                .toString(),
          ),
        );
      }
      final asset = Artifact(
        'app.AppImage',
        data.length,
        sha256.convert(data).toString(),
        chunks: chunks,
      );
      wire = await Release(
        app: 'demo',
        channel: 'stable',
        target: 'linux-x64',
        version: version,
        installer: asset,
      ).sign(key);
      final offer = (await host.check())!;
      final estimate = await host.estimateDownload(offer);
      expect(ranges, isEmpty);
      await host.download(offer);
      // Corruption can increase the actual transfer beyond the preview.
      if (version != '1.5.0' && version != '1.6.1') {
        expect(estimate.requests, ranges.length);
        expect(estimate.bytes, host.lastEvent!.transferred);
      }
      expect(await host.estimateDownload(offer), (
        bytes: 0,
        requests: 0,
        differential: false,
      ));
      expect((await host.pendingInstaller())!.version, version);
    }

    final progress = <UpdateEvent>[];
    host.events.listen(progress.add);
    await stage('1.1.0', [1, 2, 3, 4]);
    expect(ranges, [null]);
    await stage('1.4.0', [5, 6, 3, 4]);
    expect(peak, 2);
    expect(ranges.toSet(), {'bytes=0-262143', 'bytes=262144-524287'});
    final cache = dir.listSync().whereType<Directory>().firstWhere(
      (d) => d.path.contains('chunks-'),
    );
    final files = cache.listSync().whereType<File>();
    expect(files.length, 4);
    await files.first.writeAsBytes([0]);
    await stage('1.5.0', [6, 4, 5, 3]);
    expect(ranges.length, 1);
    await stage('1.6.0', [4, 6, 3, 5]);
    expect(host.lastEvent!.transferred, 0);
    expect(host.lastEvent!.received, 4 * size);
    expect(ranges, isEmpty);
    // Even a previously verified hit of the expected length must be
    // checked again when starting another download.
    final damaged = files.last;
    final correct = await damaged.readAsBytes();
    final altered = Uint8List.fromList(correct);
    altered.last ^= 1;
    await damaged.writeAsBytes(altered);
    await stage('1.6.1', [4, 6, 3, 5]);
    expect(ranges, hasLength(1));
    expect(ranges.single, isNotNull);
    expect(await damaged.readAsBytes(), orderedEquals(correct));
    await stage('1.6.2', [4, 6, 3, 5]);
    expect(ranges, isEmpty);
    // Two concurrent references, then repetitions in later batches.
    await stage('1.7.0', [8, 8, 9, 8, 9, 8]);
    expect(ranges, ['bytes=0-262143', 'bytes=524288-786431']);
    final last = progress.lastWhere((e) => e.phase == Phase.downloading);
    expect(last.transferred, size * 2);
    expect(last.received, size * 6);
    expect(last.total, size * 6);
    // Evict the first chunk from the bounded window and fetch it again.
    final unique = List.generate(17, (i) => 30 + i);
    await stage('1.8.0', [...unique, 30, 30]);
    // One saved chunk cannot justify 18 requests at 16 KiB overhead each.
    expect(ranges, [null]);
    final retainedValues = <int>{};
    for (final file in cache.listSync().whereType<File>()) {
      retainedValues.add((await file.readAsBytes()).first);
    }
    // Keep the last occurrence of each distinct range, even on a full GET.
    expect(retainedValues, {44, 45, 46, 30});
    await stage('1.9.0', [...unique.map((n) => n + 40), 70, 70, 70]);
    expect(ranges, hasLength(18));
    expect(ranges.last, 'bytes=4456448-4718591');
    final retained = await host.downloadCacheUsage(includeSharedChunks: true);
    expect(retained.chunkBytes, 4 * size);
    expect(retained.chunkFiles, 4);
    expect((await host.clearDownloadCache()).chunkFiles, 0);
    expect(await host.clearDownloadCache(includeSharedChunks: true), retained);
    expect(
      (await host.downloadCacheUsage(includeSharedChunks: true)).chunkBytes,
      0,
    );
    expect((await host.pendingInstaller())!.version, '1.9.0');
    // The payload fits. Storing even one chunk would consume the space
    // reserved for the host and the journal.
    available = reserve + size;
    await stage('1.10.0', [77]);
    expect(
      (await host.downloadCacheUsage(includeSharedChunks: true)).chunkFiles,
      0,
    );
    available = reserve + 5 * Release.maxManifestBytes + size;
    await stage('1.11.0', [77, 78]);
    expect(
      (await host.downloadCacheUsage(includeSharedChunks: true)).chunkFiles,
      1,
    );
  });
  test('an unavailable encoder leaves no partial sidecar and respects existing files', () async {
    final dir = await Directory.systemTemp.createTemp('kit-compress-');
    addTearDown(() => dir.delete(recursive: true));
    final source = await File('${dir.path}/app.exe').writeAsString('bytes');
    final output = File('${source.path}.zst');
    Future<Artifact> encode() =>
        Artifact.fromFile(source, zstdPath: '${dir.path}/nonexistent-encoder');
    await expectLater(encode(), throwsA(isA<ProcessException>()));
    expect(await output.exists(), isFalse);
    await output.writeAsString('previous');
    await expectLater(encode(), throwsA(isA<FileSystemException>()));
    expect(await output.readAsString(), 'previous');
    expect(await source.readAsString(), 'bytes');
  });

  test(
    'cancel a stalled decoder before fallback and await child exit',
    () async {
      final dir = await Directory.systemTemp.createTemp('kit-decoder-');
      addTearDown(() => dir.delete(recursive: true));
      final decoder = await File(
        '${dir.path}/decoder',
      ).writeAsString('#!/bin/sh\ntouch "\$0.started"\nexec /bin/sleep 30\n');
      expect(
        (await Process.run('/bin/chmod', ['700', decoder.path])).exitCode,
        0,
      );
      final marker = File('${decoder.path}.started');
      final key = await Ed25519().newKeyPair();
      final data = Uint8List(100000);
      final frame = Uint8List(10);
      final digest = sha256.convert(data).toString();
      final asset = Artifact(
        'app.exe',
        data.length,
        digest,
        chunks: [
          ContentChunk(
            data.length,
            digest,
            frame.length,
            sha256.convert(frame).toString(),
          ),
        ],
      );
      final envelope = await Release(
        app: 'demo',
        channel: 'stable',
        target: 'windows-x64',
        version: '1.0.1',
        installer: asset,
      ).sign(key);
      final requests = <String>[];
      final kit = UpdateKit(
        app: 'demo',
        channel: 'stable',
        target: 'windows-x64',
        current: '1.0.0',
        abi: 'v1',
        storage: dir,
        publicKey: base64Encode((await key.extractPublicKey()).bytes),
        client: MockClient((r) async {
          requests.add(r.url.path);
          if (r.url.path.endsWith('.json')) return http.Response(envelope, 200);
          return http.Response.bytes(
            frame,
            206,
            headers: {'content-range': 'bytes 0-9/10'},
          );
        }),
        feed: Uri.https('host.example', '/feed.json'),
        zstdPath: decoder.absolute.path,
      );
      addTearDown(kit.dispose);
      final done = expectLater(
        kit.download((await kit.check())!),
        throwsA(isA<http.RequestAbortedException>()),
      );
      for (int i = 0; i < 500 && !await marker.exists(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await marker.exists(), isTrue);
      kit.cancel();
      await done.timeout(const Duration(seconds: 5));
      expect(kit.lastEvent?.phase, Phase.cancelled);
      expect(requests, ['/feed.json', '/app.exe.zst']);
      expect(await kit.pendingInstaller(), isNull);
    },
    skip: Platform.isWindows,
  );

  final zstd = Platform.environment['KIT_TEST_ZSTD'];
  test('compressed ranges stop at 4 MiB and skip repeated chunks', () async {
    const size = 3 * 1024 * 1024;
    final items = [
      for (final id in ['1', '2', '3'])
        ContentChunk(size, id * 64, size * 2 ~/ 3, 'f' * 64),
    ];
    final asset = Artifact('app.exe', size * 3, 'e' * 64, chunks: items);
    expect(await asset.estimateTransfer(useZstd: true), (
      bytes: size * 2,
      requests: 2,
      differential: true,
    ));
    final repeated = ContentChunk(ContentChunk.minimum, '1' * 64, 50, 'e' * 64);
    final next = ContentChunk(ContentChunk.minimum, '2' * 64, 60, 'd' * 64);
    final split = Artifact(
      'app.exe',
      ContentChunk.minimum * 3,
      'b' * 64,
      chunks: [repeated, repeated, next],
    );
    expect(await split.estimateTransfer(useZstd: true), (
      bytes: 110,
      requests: 2,
      differential: true,
    ));
  });

  test('one range spans several decoder batches and independently checks every frame', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final key = await Ed25519().newKeyPair();
    final chunks = <ContentChunk>[];
    final wire = BytesBuilder();
    final raw = BytesBuilder();
    for (var index = 0; index < 5; index++) {
      final data = Uint8List(ContentChunk.minimum)
        ..fillRange(0, ContentChunk.minimum, index);
      final file = await File('${dir.path}/part$index').writeAsBytes(data);
      final part = await Artifact.fromFile(file, zstdPath: zstd);
      chunks.add(part.chunks.single);
      raw.add(data);
      wire.add(await File('${file.path}.zst').readAsBytes());
    }
    final frames = wire.takeBytes();
    final bytes = raw.takeBytes();
    final asset = Artifact(
      'demo.exe',
      bytes.length,
      sha256.convert(bytes).toString(),
      chunks: chunks,
    );
    final manifest = await Release(
      app: 'demo',
      channel: 'stable',
      target: 'windows-x64',
      version: '1.1.0',
      installer: asset,
    ).sign(key);
    for (final mode in ['intact', 'damaged', 'limited']) {
      final requests = <String>[];
      final client = MockClient((r) async {
        if (r.url.path == '/feed.json') return http.Response(manifest, 200);
        requests.add(r.url.path);
        if (r.url.path == '/demo.exe') return http.Response.bytes(bytes, 200);
        final range = '0-${frames.length - 1}';
        expect(r.headers['range'], 'bytes=$range');
        final response = Uint8List.fromList(frames);
        if (mode != 'intact') response.last ^= 1;
        return http.Response.bytes(
          response,
          206,
          headers: {'content-range': 'bytes $range/${frames.length}'},
        );
      });
      final kit = UpdateKit(
        app: 'demo',
        channel: 'stable',
        target: 'windows-x64',
        current: '1.0.0',
        abi: 'v1',
        storage: await dir.createTemp(),
        publicKey: base64Encode((await key.extractPublicKey()).bytes),
        client: client,
        feed: Uri.https('host.example', '/feed.json'),
        zstdPath: zstd,
        parallelism: 2,
      );
      addTearDown(kit.close);
      final offer = (await kit.check())!;
      expect(await kit.estimateDownload(offer), (
        bytes: frames.length,
        requests: 1,
        differential: true,
      ));
      final downloading = kit.download(
        offer,
        maxTransferBytes: mode == 'damaged' ? null : frames.length,
      );
      if (mode == 'limited') {
        await expectLater(downloading, throwsA(isA<TransferLimitException>()));
        expect(await kit.pendingInstaller(), isNull);
      } else {
        await downloading;
        expect(
          kit.lastEvent!.transferred,
          frames.length + (mode == 'damaged' ? bytes.length : 0),
        );
        expect((await kit.pendingInstaller())!.installer!.digest, asset.digest);
      }
      expect(requests, ['/demo.exe.zst', if (mode == 'damaged') '/demo.exe']);
    }
  }, skip: zstd == null);
  test('signed Zstandard frame downloads only compressed bytes and recovers if corrupt', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final key = await Ed25519().newKeyPair();
    final source = await File('${dir.path}/app.exe')
        .writeAsBytes(Uint8List(800000));
    final asset = await Artifact.fromFile(source, zstdPath: zstd);
    final sidecar = File('${source.path}.zst');
    await asset.verifySidecar(sidecar);
    final payload = await sidecar.readAsBytes();
    expect(payload.length, lessThan(10000));
    final estimate = await asset.estimateTransfer(useZstd: true);
    final envelope = await Release(
      app: 'demo',
      channel: 'stable',
      target: 'windows-x64',
      version: '1.0.1',
      installer: asset,
    ).sign(key);
    for (final damage in [false, true]) {
      var full = 0, compressed = 0;
      final client = MockClient((r) async {
        if (r.url.path.endsWith('.json')) return http.Response(envelope, 200);
        if (r.url.path.endsWith('.zst')) {
          compressed++;
          final data = Uint8List.fromList(payload);
          if (damage) data[0] ^= 1;
          return http.Response.bytes(
            data,
            206,
            headers: {
              'content-range': 'bytes 0-${data.length - 1}/${data.length}',
            },
          );
        }
        full++;
        return http.Response.bytes(await source.readAsBytes(), 200);
      });
      final kit = UpdateKit(
        app: 'demo',
        channel: 'stable',
        target: 'windows-x64',
        current: '1.0.0',
        abi: 'v1',
        storage: await dir.createTemp(),
        publicKey: base64Encode((await key.extractPublicKey()).bytes),
        client: client,
        feed: Uri.https('host.example', '/feed.json'),
        zstdPath: zstd,
      );
      addTearDown(kit.dispose);
      await kit.download((await kit.check())!);
      expect(compressed, 1);
      if (!damage) {
        expect(estimate.requests, compressed + full);
        expect(estimate.bytes, kit.lastEvent!.transferred);
      }
      expect(full, damage ? 1 : 0);
      expect(kit.lastEvent!.received, asset.size);
      expect(kit.lastEvent!.total, asset.size);
      expect(
        kit.lastEvent!.transferred,
        payload.length + (damage ? asset.size : 0),
      );
      expect((await kit.pendingInstaller())!.version, '1.0.1');
    }
  }, skip: zstd == null);
}
