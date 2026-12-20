// Deployment transactions on disposable local directories with real signatures.
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root, site;
  late File live;
  late SimpleKeyPair signer;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('kit-publication-');
    site = Directory(p.join(root.path, 'site'));
    live = File(p.join(site.path, 'update.json'));
    signer = await Ed25519().newKeyPair();
  });
  tearDown(() => root.delete(recursive: true));

  Future<Publication> build(
    int revision, {
    String? name,
    String? version,
    Set<String> revoked = const {},
    String channel = 'stable',
    String app = 'test',
  }) async {
    final dir = await root.createTemp('publish-');
    final installer = await File(
      p.join(dir.path, name ?? 'test-$revision.AppImage'),
    ).writeAsString('demo $revision');
    final release = Release(
      app: app,
      target: 'linux-x64',
      channel: channel,
      sequence: revision,
      version: version ?? '$revision.0.0',
      revoked: revoked,
      installer: await Artifact.fromFile(installer),
    );
    final manifest = await File(p.join(dir.path, 'update.json'))
        .writeAsString(await release.sign(signer));
    return Publication.open(manifest, await signer.extractPublicKey());
  }

  Future<void> deploy(Publication source) async {
    await source.publishDirectory(site, promote: false);
    await source.publishDirectory(site, promote: true);
  }

  test('failed promotion preserves previous policy and resumes without replacing immutable assets', () async {
    final first = await build(1);
    await deploy(first);
    final next = await build(2);
    final file = File(p.join(site.path, 'test-2.AppImage'));
    await next.publishDirectory(site, promote: false, preview: true);
    expect(await file.exists(), isFalse);
    await next.publishDirectory(site, promote: false);
    await file.delete();
    await expectLater(
      next.publishDirectory(site, promote: true),
      throwsFormatException,
    );
    expect(await live.readAsString(), first.envelope);
    await next.publishDirectory(site, promote: false);
    await file.writeAsString('broken');
    await expectLater(
      next.publishDirectory(site, promote: true),
      throwsFormatException,
    );
    await expectLater(
      next.publishDirectory(site, promote: false),
      throwsFormatException,
    );
    expect(await file.readAsString(), 'broken');
    expect(await live.readAsString(), first.envelope);
    await file.delete();
    await deploy(next);
    await deploy(next);
    expect(await live.readAsString(), next.envelope);
    expect(
      await File(p.join(site.path, 'test-1.AppImage')).readAsString(),
      'demo 1',
    );
    await expectLater(deploy(first), throwsFormatException);
    expect(await live.readAsString(), next.envelope);
  });

  test('deployment keeps identity and prior revocations even if an old asset disappeared', () async {
    const blocked = {'0.1.0'};
    final first = await build(1, revoked: blocked);
    await deploy(first);
    await File(p.join(site.path, 'test-1.AppImage')).delete();
    for (final invalid in [
      await build(2, revoked: blocked, name: 'test-1.AppImage'),
      await build(2, revoked: blocked, app: 'different'),
      await build(2, revoked: blocked, channel: 'beta'),
      await build(2, revoked: blocked, version: '0.9.0'),
      await build(2),
    ]) {
      await expectLater(deploy(invalid), throwsFormatException);
      expect(await live.readAsString(), first.envelope);
    }
    expect(await File(p.join(site.path, 'test-1.AppImage')).exists(), isFalse);
    final next = await build(2, revoked: blocked);
    await deploy(next);
    expect(await live.readAsString(), next.envelope);
  });

  test(
    'a linked destination or signed asset cannot redirect publication',
    () async {
      final release = await build(1);
      final other = await root.createTemp('outside-');
      final victim = await File(p.join(other.path, 'unchanged'))
          .writeAsString('demo 1');
      await Link(site.path).create(other.path);
      await expectLater(deploy(release), throwsFormatException);
      await Link(site.path).delete();
      await site.create();
      await Link(p.join(site.path, 'test-1.AppImage')).create(victim.path);
      await expectLater(deploy(release), throwsFormatException);
      expect(await live.exists(), isFalse);
      expect(await victim.readAsString(), 'demo 1');
    },
    skip: Platform.isWindows,
  );
}
