import 'dart:async';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/portable.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root, home, source;
  late SimpleKeyPair keys;
  late SimplePublicKey key;
  late String first, second;
  late int free;
  late File draft;
  Future<String> seal(Directory tree, String version) =>
      signBundle(tree, 'demo', version, 'run', keys);
  Future<void> write(Directory tree, String body) async {
    final entry = await File(p.join(tree.path, 'run')).writeAsString(
      '#!/bin/sh\nset -eu\n$body\necho "UPDATE_READY \$UPDATE_TRIAL"\n',
    );
    if (!Platform.isWindows) {
      expect(
        (await Process.run('/bin/chmod', ['755', entry.path])).exitCode,
        0,
      );
    }
  }

  PortableInstallation open({Future<bool> Function(BundleSlot)? check}) =>
      PortableInstallation(
        root: home,
        app: 'demo',
        entry: 'run',
        key: key,
        version: '1.0.0',
        signature: first,
        platformCheck: check ?? (_) async => true,
        freeBytes: (_) async => free,
        reserveBytes: 10,
      );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('portable-');
    home = await root.createTemp('home-');
    source = await root.createTemp('source-');
    final base = await Directory(p.join(home.path, 'versions', '1.0.0'))
        .create(recursive: true);
    final data = await Directory(p.join(home.path, 'data', 'original'))
        .create(recursive: true);
    draft = await File(p.join(data.path, 'draft')).writeAsString('saved');
    keys = await Ed25519().newKeyPair();
    key = await keys.extractPublicKey();
    free = 1024 * 1024;
    await write(base, r'test "$(cat "$UPDATE_PROFILE/draft")" = saved');
    await write(source, r'''test "$(cat "$UPDATE_PROFILE/draft")" = saved || test "$(cat "$UPDATE_PROFILE/draft")" = edited
printf edited > "$UPDATE_PROFILE/draft"''');
    first = await seal(base, '1.0.0');
    second = await seal(source, '2.0.0');
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'preserves the active draft across relocation and a failed next trial',
    () async {
      expect(await open().run(), (
        version: '1.0.0',
        rolledBack: false,
        exitCode: 0,
      ));
      await open().stage(source, '2.0.0', second);
      await source.delete(recursive: true);
      expect((await open().run()).version, '2.0.0');
      expect(await draft.readAsString(), 'saved');
      home = await home.rename(p.join(root.path, 'moved home'));
      expect((await open().run()).version, '2.0.0');
      await source.create();
      await write(source, r'''printf damaged > "$UPDATE_PROFILE/draft"
exit 1''');
      final third = await seal(source, '3.0.0');
      await open().stage(source, '3.0.0', third);
      expect(await open().run(), (
        version: '2.0.0',
        rolledBack: true,
        exitCode: 0,
      ));
      expect((await open().run()).version, '2.0.0');
      final drafts = await Directory(p.join(home.path, 'data'))
          .list(recursive: true)
          .where((file) => file is File && p.basename(file.path) == 'draft')
          .asyncMap((file) => File(file.path).readAsString())
          .toList();
      expect(drafts, unorderedEquals(['saved', 'edited', 'damaged']));
      await File(p.join(home.path, 'slots.json')).delete();
      await expectLater(open().run(), throwsA(isA<RecoveryRequired>()));
    },
    skip: Platform.isWindows,
  );

  test('low space, disappeared media, tampering and wrong platform retain the current install', () async {
    Future<void> stage() => open().stage(source, '2.0.0', second);
    free = 17;
    await expectLater(stage(), throwsA(isA<RecoveryRequired>()));
    free = 1024 * 1024;
    await expectLater(
      open(check: (slot) async => slot.version == '1.0.0')
          .stage(source, '2.0.0', second),
      throwsFormatException,
    );
    await expectLater(
      open().stage(source, '../escape', second),
      throwsFormatException,
    );
    await write(source, 'exit 2');
    await expectLater(stage(), throwsFormatException);
    await source.rename(p.join(root.path, 'removed'));
    await expectLater(stage(), throwsA(isA<FileSystemException>()));
    expect(await draft.readAsString(), 'saved');
    expect(await File(p.join(home.path, 'slots.json')).exists(), isFalse);
    expect(await Directory(p.join(home.path, 'versions')).list().length, 1);
  });
  test('rejects concurrent launcher ownership', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final check = open(
      check: (slot) async {
        started.complete();
        await release.future;
        return false;
      },
    ).stage(source, '2.0.0', second);
    await started.future;
    await expectLater(open().run(), throwsA(isA<RecoveryRequired>()));
    release.complete();
    await expectLater(check, throwsFormatException);
    expect(await draft.readAsString(), 'saved');
  });
  test(
    'a disconnected staging directory cannot replace the selection',
    () async {
      Directory? detached;
      final installation = open(
        check: (slot) async {
          if (slot.version == '2.0.0') {
            detached = await slot.root.parent.rename(
              p.join(root.path, 'offline'),
            );
          }
          return true;
        },
      );
      await expectLater(
        installation.stage(source, '2.0.0', second),
        throwsA(isA<FileSystemException>()),
      );
      expect(detached, isNotNull);
      expect(await draft.readAsString(), 'saved');
      expect(await File(p.join(home.path, 'slots.json')).exists(), isFalse);
      expect(await Directory(p.join(home.path, 'versions')).list().length, 1);
    },
  );
  test('read-only portable root cannot select an upgrade', () async {
    await Process.run('/bin/chmod', ['555', home.path]);
    try {
      final canWrite = await File(p.join(home.path, 'test-write'))
          .create()
          .then((_) => true, onError: (_) => false);
      if (canWrite) {
        markTestSkipped('Host bypasses the read-only permission bits');
        return;
      }
      await expectLater(
        open().stage(source, '2.0.0', second),
        throwsA(isA<FileSystemException>()),
      );
      expect(await draft.readAsString(), 'saved');
    } finally {
      await Process.run('/bin/chmod', ['755', home.path]);
    }
  }, skip: Platform.isWindows);
}
