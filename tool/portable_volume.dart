// Opt-in macOS probe. Only mount and eject the image created in this process.
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/portable.dart';
import 'package:flutter_update_kit/preflight.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:path/path.dart' as p;

void require(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<void> main(List<String> args) async {
  if (!Platform.isMacOS ||
      args.length != 1 ||
      args.first != '--isolated-disk-image') {
    throw UnsupportedError('Use --isolated-disk-image on macOS');
  }
  final temp = await Directory.systemTemp.createTemp('kit-volume-');
  final root = await temp.resolveSymbolicLinks();
  final image = p.join(root, 'private.dmg');
  final mount = Directory(p.join(root, 'volume'));
  var attached = false;

  Future<void> disk(List<String> command) async {
    final result = await Process.run('/usr/bin/hdiutil', command);
    if (result.exitCode != 0) throw StateError(result.stderr.toString());
  }

  Future<void> attach({bool readOnly = false}) async {
    require(!attached && !await mount.exists(), 'Unexpected mount point');
    await disk([
      'attach',
      '-nobrowse',
      '-noautoopen',
      if (readOnly) '-readonly',
      '-mountpoint',
      mount.path,
      image,
    ]);
    attached = true;
  }

  Future<void> detach() async {
    require(attached, 'Volume is not attached');
    await disk(['detach', mount.path]);
    attached = false;
  }

  final key = await Ed25519().newKeyPair();
  final public = await key.extractPublicKey();
  Future<String> write(Directory target, String version) async {
    await target.create(recursive: true);
    final entry = await File(p.join(target.path, 'run')).writeAsString(
      '#!/bin/sh\nset -eu\ntest "\$(cat "\$UPDATE_PROFILE/draft")" = saved\necho "UPDATE_READY \$UPDATE_TRIAL"\n',
    );
    require(
      (await Process.run('/bin/chmod', ['755', entry.path])).exitCode == 0,
      'chmod failed',
    );
    return signBundle(target, 'volume.demo', version, 'run', key);
  }

  Future<String> setup(Directory home) async {
    final data = await Directory(p.join(home.path, 'data', 'original'))
        .create(recursive: true);
    await File(p.join(data.path, 'draft')).writeAsString('saved');
    return write(Directory(p.join(home.path, 'versions', '1.0.0')), '1.0.0');
  }

  PortableInstallation open(
    Directory home,
    String signature, {
    Future<int> Function(Directory)? space,
  }) => PortableInstallation(
    root: home,
    app: 'volume.demo',
    entry: 'run',
    key: public,
    version: '1.0.0',
    signature: signature,
    freeBytes: space ?? availableBytes,
    platformCheck: (_) async => true,
  );

  Future<void> retained(Directory home) async {
    require(
      await File(p.join(home.path, 'data', 'original', 'draft'))
              .readAsString() ==
          'saved',
      'Draft changed',
    );
    require(
      !await File(p.join(home.path, 'slots.json')).exists(),
      'Wrong activation',
    );
    require(
      await Directory(p.join(home.path, 'versions')).list().length == 1,
      'Unexpected version',
    );
  }

  try {
    await disk([
      'create',
      '-size',
      '32m',
      '-fs',
      'HFS+',
      '-volname',
      'KitProbe',
      image,
    ]);
    await attach();
    final driveHome = Directory(p.join(mount.path, 'home'));
    final base = await setup(driveHome);
    final source = Directory(p.join(root, 'large'));
    await write(source, '2.0.0');
    final payload = await File(p.join(source.path, 'payload'))
        .open(mode: FileMode.write);
    try {
      final block = Uint8List(1024 * 1024)..fillRange(0, 1024 * 1024, 0x51);
      for (var n = 0; n < 40; n++) {
        await payload.writeFrom(block);
      }
    } finally {
      await payload.close();
    }
    final large = await signBundle(source, 'volume.demo', '2.0.0', 'run', key);
    final free = await availableBytes(driveHome);
    require(free < 40 * 1024 * 1024, 'Unexpected volume size');
    try {
      await open(driveHome, base).stage(source, '2.0.0', large);
      throw StateError('Expected space refusal');
    } on RecoveryRequired catch (e) {
      if (!e.toString().contains('Insufficient space')) rethrow;
    }
    await retained(driveHome);
    stdout.writeln('Rejected 40 MiB with $free bytes free');
    // Simulate capacity lost after preflight. Only this disposable 32 MiB
    // image can receive the write. The actual copy must hit ENOSPC.
    final stale = open(driveHome, base, space: (_) async => 64 * 1024 * 1024);
    try {
      await stale.stage(source, '2.0.0', large);
      throw StateError('Oversized write unexpectedly succeeded');
    } on FileSystemException catch (e) {
      if (e.osError?.errorCode != 28) rethrow;
    }
    await retained(driveHome);
    require(
      !await driveHome.list().any(
        (node) => p.basename(node.path).startsWith('.staging-'),
      ),
      'Left a partial tree after ENOSPC',
    );
    final afterPressure = await open(driveHome, base).run();
    require(
      afterPressure.version == '1.0.0' && afterPressure.exitCode == 0,
      'Lost installation on ENOSPC',
    );
    stdout.writeln(
      'Recovered after real ENOSPC during staging and opened v1 with original draft',
    );
    final incoming = Directory(p.join(mount.path, 'incoming'));
    final update = await write(incoming, '2.0.0');
    await detach();
    await attach(readOnly: true);
    final localSource = Directory(p.join(root, 'local'));
    final localUpdate = await write(localSource, '2.0.0');
    try {
      await open(driveHome, base).stage(localSource, '2.0.0', localUpdate);
      throw StateError('Expected read-only refusal');
    } on FileSystemException catch (e) {
      if (e.osError?.errorCode != 30) rethrow; // EROFS on macOS
    }
    await retained(driveHome);
    stdout.writeln('Read-only mount refused activation and retained draft');
    final home = Directory(p.join(root, 'installation'));
    final signature = await setup(home);
    final interrupted = open(
      home,
      signature,
      space: (dir) async {
        // Source resolution has finished. Remove the volume before copying.
        if (attached) await detach();
        return availableBytes(dir);
      },
    );
    try {
      await interrupted.stage(incoming, '2.0.0', update);
      throw StateError('Expected a missing source');
    } on FileSystemException {
      require(!attached && !await incoming.exists(), 'Source still available');
    }
    await retained(home);
    final installation = open(home, signature);
    final original = await installation.run();
    require(original.version == '1.0.0' && original.exitCode == 0, 'Lost base');
    await attach(readOnly: true);
    await installation.stage(incoming, '2.0.0', update);
    await detach();
    final result = await installation.run();
    require(result.version == '2.0.0' && result.exitCode == 0, 'Retry failed');
    stdout.writeln(
      'Unmounted during staging, launched v1, remounted and retried, launched v2 offline with draft',
    );
  } finally {
    if (attached) await detach();
    await temp.delete(recursive: true);
  }
}
