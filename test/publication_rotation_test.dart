// Static publisher rotation uses two independent signing identities. Only
// verification of the previously deployed policy can use the previous key.
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root, site;
  late File feed, staged;
  late SimpleKeyPair oldSigner, signer;
  late SimplePublicKey previous, current, other;
  late Publication old, next;

  Future<Publication> build(
    SimpleKeyPair key, {
    int sequence = 3,
    String version = '2.0.0',
    String app = 'demo',
    String channel = 'stable',
    String target = 'linux-x64',
    String name = 'next.AppImage',
    Set<String> revoked = const {'0.5.0'},
  }) async {
    final output = await root.createTemp('build-');
    final installer = await File(p.join(output.path, name))
        .writeAsString('release $sequence');
    final release = Release(
      app: app,
      channel: channel,
      target: target,
      sequence: sequence,
      version: version,
      revoked: revoked,
      installer: await Artifact.fromFile(installer),
    );
    final file = await File(p.join(output.path, 'update.json'))
        .writeAsString(await release.sign(key));
    return Publication.open(file, await key.extractPublicKey());
  }

  setUpAll(() async {
    oldSigner = await Ed25519().newKeyPair();
    signer = await Ed25519().newKeyPair();
    previous = await oldSigner.extractPublicKey();
    current = await signer.extractPublicKey();
    other = await (await Ed25519().newKeyPair()).extractPublicKey();
  });
  setUp(() async {
    root = await Directory.systemTemp.createTemp('kit-rotate-');
    site = Directory(p.join(root.path, 'site'));
    feed = File(p.join(site.path, 'update.json'));
    staged = File(p.join(site.path, 'next.AppImage'));
    old = await build(
      oldSigner,
      sequence: 2,
      version: '1.0.0',
      name: 'old.AppImage',
    );
    next = await build(signer);
  });
  tearDown(() => root.delete(recursive: true));

  Future<void> deployOld() async {
    await old.publishDirectory(site, promote: false);
    await old.publishDirectory(site, promote: true);
  }

  Future<void> rotate({bool promote = false, bool preview = false}) =>
      next.publishDirectory(
        site,
        promote: promote,
        preview: preview,
        previousPublicKey: previous,
      );

  test(
    'each step requires explicit trust until promotion, then retries work',
    () async {
      await deployOld();
      await expectLater(
        Publication.open(next.manifest, previous),
        throwsFormatException,
      );
      await expectLater(
        Publication.open(old.manifest, current),
        throwsFormatException,
      );
      await rotate(preview: true);
      expect(await staged.exists(), isFalse);
      await expectLater(
        next.publishDirectory(site, promote: false),
        throwsFormatException,
      );
      expect(await staged.exists(), isFalse);
      await rotate();
      await rotate(promote: true, preview: true);
      expect(await staged.readAsString(), 'release 3');
      expect(await feed.readAsString(), old.envelope);
      await expectLater(
        next.publishDirectory(site, promote: true),
        throwsFormatException,
      );
      await rotate(promote: true);
      await rotate();
      await rotate(promote: true);
      await next.publishDirectory(site, promote: true);
      expect((await Publication.open(feed, current)).envelope, next.envelope);
      await expectLater(
        Publication.open(feed, previous),
        throwsFormatException,
      );

      final retired = await build(
        oldSigner,
        sequence: 4,
        name: 'retired.AppImage',
      );
      await expectLater(
        retired.publishDirectory(site, promote: false),
        throwsFormatException,
      );
      expect(await feed.readAsString(), next.envelope);
    },
  );

  test('rotation never bootstraps a missing feed even in preview', () async {
    await expectLater(rotate(preview: true), throwsFormatException);
    await expectLater(rotate(), throwsFormatException);
    expect(await site.exists(), isFalse);
    await site.create();
    await expectLater(rotate(), throwsFormatException);
    expect(await staged.exists(), isFalse);
    await deployOld();
    await rotate();
    await feed.delete();
    await expectLater(rotate(promote: true), throwsFormatException);
    expect(await feed.exists(), isFalse);
  });

  test(
    'rejects unknown keys and rechecks the deployed signature during promotion',
    () async {
      await deployOld();
      for (final key in [
        other,
        SimplePublicKey(previous.bytes, type: KeyPairType.x25519),
      ]) {
        await expectLater(
          next.publishDirectory(site, promote: false, previousPublicKey: key),
          throwsFormatException,
        );
      }
      expect(await staged.exists(), isFalse);
      await rotate();
      final foreign = await build(await Ed25519().newKeyPair(), sequence: 2);
      await feed.writeAsString(foreign.envelope);
      await expectLater(rotate(promote: true), throwsFormatException);
      expect(await feed.readAsString(), foreign.envelope);
      await feed.writeAsString('damaged');
      await expectLater(rotate(promote: true), throwsFormatException);
      expect(await feed.readAsString(), 'damaged');
    },
  );

  test('rotation preserves identity, ordering, withdrawals and immutable filenames', () async {
    await deployOld();
    final oldFile = File(p.join(site.path, 'old.AppImage'));
    await oldFile.delete();
    for (final candidate in [
      await build(signer, sequence: 2),
      await build(signer, version: '0.9.0'),
      await build(signer, app: 'another'),
      await build(signer, channel: 'beta'),
      await build(signer, target: 'linux-arm64'),
      await build(signer, revoked: {}),
      await build(signer, name: 'old.AppImage'),
    ]) {
      await expectLater(
        candidate.publishDirectory(
          site,
          promote: false,
          previousPublicKey: previous,
        ),
        throwsFormatException,
      );
    }
    expect(await feed.readAsString(), old.envelope);
    expect(await staged.exists(), isFalse);
    expect(await oldFile.exists(), isFalse);
  });
}
