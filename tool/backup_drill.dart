// Disposable offline recovery inventory. Never export a private signing seed.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:path/path.dart' as p;

File _file(Directory root, String name) => File(p.join(root.path, name));

/// Provision the archive in a new private directory. Pass its digest to the
/// second operator independently of the archive itself.
Future<void> main(List<String> args) async {
  if (args.length != 1) throw ArgumentError('Expected a new backup directory');
  stdout.writeln(await createBackup(Directory(args.single).absolute));
}

Future<String> createBackup(Directory root) async {
  if (await FileSystemEntity.type(root.path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw ArgumentError('Choose an unused backup directory');
  }
  final staging = await root.parent.createTemp('.kit-backup-');
  try {
    final old = await Ed25519().newKeyPair();
    final next = await Ed25519().newKeyPair();
    final inventory = jsonEncode({
      'original': base64Encode((await old.extractPublicKey()).bytes),
      'replacement': base64Encode((await next.extractPublicKey()).bytes),
    });
    await _file(staging, 'inventory.json').writeAsString(inventory);
    final v2 = await _file(staging, 'v2.AppImage').writeAsString('inert v2');
    final v3 = await _file(staging, 'v3.AppImage').writeAsString('inert v3');
    final offer = Release(
      app: 'demo',
      channel: 'stable',
      target: 'linux-x64',
      version: '2.0.0',
      sequence: 1,
      rollout: 5,
      notes: 'private draft contents',
      installer: await Artifact.fromFile(v2),
    );
    final paused = offer.withHealth(
      RolloutHealth(
        version: offer.version,
        samples: 1,
        failures: 0,
        minimumSamples: 5,
        maxFailureBasisPoints: 100,
      ),
      nextSequence: 2,
      requestedRollout: 50,
    );
    final withdrawn = paused.withRevocations(
      versions: {offer.version},
      nextSequence: 3,
    );
    final fixed = Release(
      app: offer.app,
      channel: offer.channel,
      target: offer.target,
      version: '3.0.0',
      sequence: 4,
      revoked: withdrawn.revoked,
      installer: await Artifact.fromFile(v3),
    );
    for (final release in [offer, paused, withdrawn, fixed]) {
      final dir = await Directory(p.join(staging.path, '${release.sequence}'))
          .create();
      await _file(
        dir,
        'update.json',
      ).writeAsString(await release.sign(release == fixed ? next : old));
      final file = release == fixed ? v3 : v2;
      await file.copy(p.join(dir.path, p.basename(file.path)));
    }
    await v2.delete();
    await v3.delete();
    await staging.rename(root.path);
    return crypto.sha256.convert(utf8.encode(inventory)).toString();
  } finally {
    if (await staging.exists()) await staging.delete(recursive: true);
  }
}

/// Verify the out-of-band key inventory and every retained release before
/// starting either server. Only the test harness consumes these inert files.
Future<
  ({SimplePublicKey old, SimplePublicKey next, List<Publication> releases})
>
readBackup(Directory root, String fingerprint) async {
  final inventory = _file(root, 'inventory.json');
  final bytes = await inventory
      .openRead(0, 1025)
      .fold<List<int>>([], (a, b) => a..addAll(b));
  if (bytes.length > 1024 ||
      crypto.sha256.convert(bytes).toString() != fingerprint) {
    throw const FormatException('Unexpected recovery inventory');
  }
  final keys = jsonDecode(utf8.decode(bytes)) as Map;
  SimplePublicKey key(String field) => SimplePublicKey(
    base64Decode(keys[field] as String),
    type: KeyPairType.ed25519,
  );
  final old = key('original'), next = key('replacement');
  if (old == next) throw const FormatException('Expected a rotated signer');
  final releases = <Publication>[];
  for (final n in [1, 2, 3, 4]) {
    final source = await Publication.open(
      File(p.join(root.path, '$n', 'update.json')),
      n == 4 ? next : old,
    );
    if (source.release.sequence != n) {
      throw const FormatException('Wrong release order');
    }
    await source.verifyFiles();
    releases.add(source);
  }
  return (old: old, next: next, releases: releases);
}
