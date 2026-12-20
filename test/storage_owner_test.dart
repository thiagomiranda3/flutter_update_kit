// Competing sessions and owner shutdown within the app's updater isolate.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('kit-owner-');
  });
  tearDown(() => root.delete(recursive: true));
  UpdateKit session({
    Directory? dir,
    String app = 'demo',
    String channel = 'stable',
    http.Client? client,
    Directory? shared,
    String? key,
    bool exclusiveStorage = true,
    int cacheBytes = 0,
  }) {
    final kit = UpdateKit(
      app: app,
      target: 'linux-x64',
      channel: channel,
      current: '1.0.0',
      abi: 'A',
      storage: dir ?? root,
      exclusiveStorage: exclusiveStorage,
      sharedChunkStorage: shared,
      cacheBytes: cacheBytes,
      publicKey: key ?? base64Encode(List.filled(32, 7)),
      feed: Uri.https('updates.invalid', '/update.json'),
      retries: 0,
      client: client,
    );
    addTearDown(kit.close);
    return kit;
  }

  test('sharing requires a private existing absolute root and locks', () async {
    expect(
      () => session(shared: root, exclusiveStorage: false),
      throwsFormatException,
    );
    expect(() => session(shared: Directory('cache')), throwsFormatException);
    final missing = Directory(p.join(root.path, 'missing'));
    final kit = session(shared: missing);
    await expectLater(
      kit.clearDownloadCache(includeSharedChunks: true),
      throwsA(isA<FileSystemException>()),
    );
    expect(await missing.exists(), isFalse);
  });

  test(
    'shared cleanup respects a live transfer and releases on cancel',
    () async {
      final shared = await root.createTemp('cache-');
      final key = await Ed25519().newKeyPair();
      final file = await File(p.join(root.path, 'demo.AppImage'))
          .writeAsString('bundle');
      final wire = await Release(
        app: 'demo',
        channel: 'stable',
        target: 'linux-x64',
        version: '2.0.0',
        installer: await Artifact.fromFile(file, fastCdc: true),
      ).sign(key);
      final stalled = StreamController<List<int>>();
      addTearDown(stalled.close);
      final kit = session(
        dir: await root.createTemp('one-'),
        key: base64Encode((await key.extractPublicKey()).bytes),
        shared: shared,
        cacheBytes: 1024,
        client: MockClient.streaming((request, _) async {
          if (request.url.path.endsWith('.json')) {
            return http.StreamedResponse(Stream.value(utf8.encode(wire)), 200);
          }
          stalled.add([1]);
          return http.StreamedResponse(stalled.stream, 200);
        }),
      );
      final second = session(
        dir: await root.createTemp('two-'),
        shared: shared,
        channel: 'beta',
      );
      final started = kit.events.firstWhere(
        (e) => e.phase == Phase.downloading,
      );
      final transfer = expectLater(
        kit.download((await kit.check())!),
        throwsA(isA<http.RequestAbortedException>()),
      );
      await started;
      // Including chunks must contend even if this updater's cache is disabled.
      await second.downloadCacheUsage();
      await expectLater(
        second.clearDownloadCache(includeSharedChunks: true),
        throwsA(isA<UpdateStorageBusy>()),
      );
      await session(
        app: 'unrelated',
        shared: shared,
      ).clearDownloadCache(includeSharedChunks: true);
      kit.cancel();
      await transfer;
      final usage = await second.clearDownloadCache(includeSharedChunks: true);
      expect(usage.chunkBytes, 0);
      expect(await kit.pendingInstaller(), isNull);
    },
  );

  test(
    'one app owns its cache and policy across channels and canonical paths',
    () async {
      final first = session();
      final other = session(
        dir: Directory(p.join(root.path, '.')),
        channel: 'beta',
      );
      final bucket = await first.installationCohort();
      await expectLater(
        other.clearDownloadCache(includeSharedChunks: true),
        throwsA(isA<UpdateStorageBusy>()),
      );
      await expectLater(
        other.installationCohort(),
        throwsA(isA<UpdateStorageBusy>()),
      );
      await session(app: 'independent').downloadCacheUsage();
      await session(dir: Directory(p.join(root.path, 'elsewhere')))
          .downloadCacheUsage();
      await first.close();
      expect(await other.installationCohort(), bucket);
      await other.clearDownloadCache(includeSharedChunks: true);
    },
  );
  test(
    'a contested check never reaches the network or creates a second lease',
    () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response('', 404);
      });
      final owner = session(client: client);
      final contender = session(client: client);
      await owner.downloadCacheUsage();
      await expectLater(contender.check(), throwsA(isA<UpdateStorageBusy>()));
      expect(calls, 0);
      await contender.close();
      await expectLater(
        session().recoveryStatus(),
        throwsA(isA<UpdateStorageBusy>()),
      );
      await owner.close();
      await session().recoveryStatus();
    },
  );
  test(
    'closing during acquisition releases ownership before close resolves',
    () async {
      final owner = session();
      final checking = expectLater(
        owner.downloadCacheUsage(),
        throwsStateError,
      );
      await owner.close();
      await checking;
      await session().downloadCacheUsage();
    },
  );
  test('a linked lock file cannot redirect writes', () async {
    final owner = session();
    await owner.downloadCacheUsage();
    await owner.close();
    final path =
        (await root.list().where((node) => node.path.endsWith('.lock')).single)
            .path;
    final unrelated = await File(p.join(root.path, 'host'))
        .writeAsString('draft');
    await File(path).delete();
    await Link(path).create(unrelated.path);
    await expectLater(
      session().downloadCacheUsage(),
      throwsA(isA<FileSystemException>()),
    );
    expect(await unrelated.readAsString(), 'draft');
  }, skip: Platform.isWindows);
}
