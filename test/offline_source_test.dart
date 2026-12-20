// Offline releases follow the signed update path and stage into private storage.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

void main() {
  late Directory root, media, storage;
  late File installer, feed;
  late SimpleKeyPair signer;
  late String public;

  Future<void> sign(int sequence) async {
    final release = Release(
      app: 'offline',
      target: 'linux-x64',
      channel: 'stable',
      version: '2.0.0',
      sequence: sequence,
      installer: await Artifact.fromFile(installer, differential: true),
    );
    await feed.writeAsString(await release.sign(signer));
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('kit-local-');
    media = await root.createTemp('drive-');
    storage = Directory(p.join(root.path, 'state'));
    installer = await File(p.join(media.path, 'demo.AppImage'))
        .writeAsString('bundle');
    feed = File(p.join(media.path, 'update.json'));
    signer = await Ed25519().newKeyPair();
    public = base64Encode((await signer.extractPublicKey()).bytes);
    await sign(3);
  });
  tearDown(() => root.delete(recursive: true));

  UpdateKit open({
    Directory? directory,
    Uri? url,
    int floor = 0,
    Directory? shared,
  }) {
    final kit = UpdateKit(
      app: 'offline',
      target: 'linux-x64',
      abi: 'app',
      channel: 'stable',
      current: '1.0.0',
      offlineDirectory: directory ?? media,
      feed: url,
      publicKey: public,
      storage: storage,
      exclusiveStorage: shared != null,
      sharedChunkStorage: shared,
      minimumSequence: floor,
      retries: 0,
    );
    addTearDown(kit.close);
    return kit;
  }

  test('policy age survives repeated exports and a damaged local timestamp never authorizes replay', () async {
    final kit = open();
    expect(await kit.policyObservation(), isNull);
    await kit.check();
    final first = (await kit.policyObservation())!;
    expect(first.firstSeenAt?.isUtc, isTrue);
    expect(first.offline, isTrue);
    await kit.check();
    expect((await kit.policyObservation())?.firstSeenAt, first.firstSeenAt);
    await kit.close();
    final next = open();
    expect((await next.policyObservation())?.firstSeenAt, first.firstSeenAt);
    final note = await storage
        .list(recursive: true)
        .firstWhere((f) => p.basename(f.path) == 'policy.observed');
    await File(note.path).writeAsString('damaged');
    final unknown = (await next.policyObservation())!;
    expect(unknown.firstSeenAt, isNull);
    expect(unknown.offline, isNull);
    expect(unknown.release.sequence, 3);
    await sign(2);
    await expectLater(next.check(), throwsFormatException);
    await sign(4);
    await next.check();
    expect((await next.policyObservation())?.firstSeenAt, isNotNull);
  });

  test('recover a confirmed module without media, then import a withdrawal without the payload', () async {
    Future<void> publish(
      int sequence,
      String version, {
      bool withdraw = false,
    }) async {
      final module = await File(p.join(media.path, 'demo.evc'))
          .writeAsString(version);
      final policy = Release(
        app: 'offline',
        target: 'linux-x64',
        abi: 'app',
        channel: 'stable',
        version: version,
        sequence: sequence,
        rollout: withdraw ? 0 : 100,
        revoked: withdraw ? {'1.1.0', '1.2.0'} : const {},
        module: await Artifact.fromFile(module),
      );
      await feed.writeAsString(await policy.sign(signer));
      if (withdraw) await module.delete();
    }

    final first = open();
    await publish(1, '1.1.0');
    await first.download((await first.check())!);
    expect((await first.boot(utf8.decode))?.value, '1.1.0');
    await first.confirm();
    await publish(2, '1.2.0');
    await first.download((await first.check())!);
    expect((await first.boot(utf8.decode))?.value, '1.2.0');
    await first.close();
    final removed = await media.rename(p.join(root.path, 'disconnected'));
    final recovered = open();
    expect((await recovered.boot(utf8.decode))?.value, '1.1.0');
    await removed.rename(media.path);
    await publish(3, '1.2.0', withdraw: true);
    expect(await recovered.check(), isNull);
    await recovered.close();
    await media.delete(recursive: true);
    final next = open();
    expect(await next.boot(utf8.decode), isNull);
    expect(await next.revokedVersions(), {'1.1.0', '1.2.0'});
  });

  test(
    'offline release survives removal of media after private staging',
    () async {
      final kit = open();
      final offer = (await kit.check())!;
      await kit.download(offer);
      await media.delete(recursive: true);
      expect((await kit.pendingInstaller())?.version, '2.0.0');
    },
  );

  test(
    'missing, removed or modified files do not become pending installers',
    () async {
      final kit = open();
      final offer = (await kit.check())!;
      final moved = await media.rename(p.join(root.path, 'ejected'));
      await expectLater(
        kit.download(offer),
        throwsA(isA<FileSystemException>()),
      );
      expect(await kit.pendingInstaller(), isNull);
      await moved.rename(media.path);
      await installer.writeAsString('damage');
      await expectLater(kit.download(offer), throwsFormatException);
      expect(await kit.pendingInstaller(), isNull);
      await installer.writeAsString('bundle');
      await kit.download(offer);
      expect((await kit.pendingInstaller())?.version, '2.0.0');
    },
  );

  test('reject network options, overlap and old policies', () async {
    expect(
      () => open(url: Uri.https('example.invalid', '/update.json')),
      throwsFormatException,
    );
    expect(() => open(directory: storage), throwsFormatException);
    expect(() => open(shared: media), throwsFormatException);
    final kit = open(floor: 2);
    await sign(1);
    await expectLater(kit.check(), throwsFormatException);
    await sign(3);
    await kit.check();
    await sign(2);
    await expectLater(kit.check(), throwsFormatException);
  });

  test(
    'stop a private copy between writes and retry without a partial installer',
    () async {
      final kit = open();
      await installer.writeAsBytes(Uint8List(Artifact.blockSize));
      await sign(4);
      final offer = (await kit.check())!;
      var progress = 0;
      final subscription = kit.events.listen((event) {
        if (event.phase == Phase.downloading && progress == 0) {
          progress = event.received;
          kit.cancel();
        }
      });
      await expectLater(
        kit.download(offer),
        throwsA(isA<http.RequestAbortedException>()),
      );
      await subscription.cancel();
      expect(progress, inInclusiveRange(1, Artifact.blockSize - 1));
      expect((await kit.downloadCacheUsage()).temporaryFiles, 0);
      expect(await kit.pendingInstaller(), isNull);
      await kit.download((await kit.check())!);
      await media.delete(recursive: true);
      expect((await kit.pendingInstaller())?.sequence, 4);
    },
  );

  for (final inaccessible in [false, true]) {
    test(
      'lose a ${inaccessible ? 'mounted share' : 'drive'} between offline ranges',
      () async {
        // Two remote ranges separated by a block of unmodified local bytes.
        // On POSIX an already-open descriptor remains readable after rename.
        // Force another lookup before the installer can be assembled.
        const size = Artifact.blockSize;
        final bytes = Uint8List(2 * size + 1)..fillRange(size, 2 * size, 42);
        final working = await File(p.join(root.path, 'current.AppImage'))
            .writeAsBytes(Uint8List.sublistView(bytes, size, 2 * size));
        await installer.writeAsBytes(bytes);
        await sign(4);
        final kit = open();
        final offer = (await kit.check())!;
        expect(
          (await kit.estimateDownload(offer, reuseFrom: working)).requests,
          2,
        );
        Directory? removed;
        final subscription = kit.events.listen((event) {
          if (event.phase != Phase.downloading || removed != null) return;
          removed = media.renameSync(p.join(root.path, 'unmounted'));
          if (inaccessible) File(media.path).writeAsStringSync('unavailable');
        });
        await expectLater(
          kit.download(offer, reuseFrom: working),
          throwsA(isA<FileSystemException>()),
        );
        await subscription.cancel();
        expect(removed, isNotNull);
        expect(await kit.pendingInstaller(), isNull);
        expect((await kit.downloadCacheUsage()).temporaryFiles, 0);
        expect(
          await working.readAsBytes(),
          Uint8List.sublistView(bytes, size, 2 * size),
        );
        if (inaccessible) await File(media.path).delete();
        await removed!.rename(media.path);
        await kit.download((await kit.check())!, reuseFrom: working);
        expect((await kit.pendingInstaller())?.sequence, 4);
      },
      skip: Platform.isWindows,
    );
  }

  test(
    'a linked installer is rejected even if the signed bytes match',
    () async {
      final kit = open();
      final offer = (await kit.check())!;
      final outside = await installer.rename(p.join(root.path, 'outside'));
      await Link(installer.path).create(outside.path);
      await expectLater(
        kit.download(offer),
        throwsA(isA<FileSystemException>()),
      );
      expect(await kit.pendingInstaller(), isNull);
    },
    skip: Platform.isWindows,
  );

  test(
    'reuse verified blocks from the installed file within the copy budget',
    () async {
      final block = List.filled(Artifact.blockSize, 42);
      final previous = await File(p.join(root.path, 'previous.AppImage'))
          .writeAsBytes(block);
      await installer.writeAsBytes([...block, 1, 2, 3]);
      await sign(4);
      final kit = open();
      await kit.download(
        (await kit.check())!,
        reuseFrom: previous,
        maxTransferBytes: 3,
      );
      expect((await kit.pendingInstaller())?.version, '2.0.0');
    },
  );
}
