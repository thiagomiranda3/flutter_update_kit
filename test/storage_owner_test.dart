// Competing sessions and owner shutdown within the app's updater isolate.
import 'dart:convert';
import 'dart:io';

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
  }) {
    final kit = UpdateKit(
      app: app,
      target: 'linux-x64',
      channel: channel,
      current: '1.0.0',
      abi: 'A',
      storage: dir ?? root,
      exclusiveStorage: true,
      publicKey: base64Encode(List.filled(32, 7)),
      feed: Uri.https('updates.invalid', '/update.json'),
      retries: 0,
      client: client,
    );
    addTearDown(kit.close);
    return kit;
  }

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
