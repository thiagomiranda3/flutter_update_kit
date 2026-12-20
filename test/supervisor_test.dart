// File-level checks for verified external launch without executing any slot.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:path/path.dart' as p;

void main() {
  test('external repair diagnostics isolate broken installations and journal errors', () async {
    final root = await Directory.systemTemp.createTemp('inspect-slots-');
    addTearDown(() => root.delete(recursive: true));
    final key = await Ed25519().newKeyPair();
    final journal = File(p.join(root.path, 'journal'));
    Future<BundleSlot> slot(String version) async {
      final app = await root.createTemp();
      await File(p.join(app.path, 'entry')).writeAsString(version);
      return BundleSlot(
        app,
        version,
        await signBundle(app, 'demo', version, 'entry', key),
      );
    }

    final base = await slot('1.0.0');
    final next = await slot('1.1.0');
    var blocked = false;
    final supervisor = BundleSupervisor(
      app: 'demo',
      entry: 'entry',
      journal: journal,
      key: await key.extractPublicKey(),
      platformCheck: (slot) async {
        if (!blocked) return true;
        if (slot == base) throw const FileSystemException('private path');
        return false;
      },
    );
    Future<InstallationReport> inspect() =>
        supervisor.inspectInstallations(base, next);
    expect(await inspect(), (
      base: SlotIntegrity.verified,
      candidate: SlotIntegrity.verified,
      selected: JournalSelection.initial,
      interruptedTrial: false,
      candidateRejected: false,
    ));
    expect(await journal.exists(), isFalse);
    blocked = true;
    final trial = jsonEncode({
      'active': base.signature,
      'trial': next.signature,
    });
    await journal.writeAsString(trial);
    expect(await inspect(), (
      base: SlotIntegrity.unavailable,
      candidate: SlotIntegrity.invalid,
      selected: JournalSelection.base,
      interruptedTrial: true,
      candidateRejected: false,
    ));
    expect(await journal.readAsString(), trial);
    blocked = false;
    await File(p.join(next.root.path, 'entry')).writeAsString('damaged');
    await base.root.rename(p.join(root.path, 'unmounted'));
    await journal.writeAsString('{');
    expect(await inspect(), (
      base: SlotIntegrity.missing,
      candidate: SlotIntegrity.invalid,
      selected: JournalSelection.unreadable,
      interruptedTrial: null,
      candidateRejected: null,
    ));
    expect(await journal.readAsString(), '{');
    await journal.writeAsString(jsonEncode({'active': next.signature}));
    expect((await inspect()).selected, JournalSelection.candidate);
    await journal.writeAsString(
      jsonEncode({'active': base64Encode(List.filled(64, 0))}),
    );
    expect((await inspect()).selected, JournalSelection.other);
  });

  test(
    'profile inspection counts retained edits without opening file contents',
    () async {
      final temp = await Directory.systemTemp.createTemp('kit-profiles-');
      addTearDown(() => temp.delete(recursive: true));
      final profiles = MigrationProfiles(Directory(p.join(temp.path, 'data')));
      final journal = File(p.join(temp.path, 'journal'));
      final supervisor = BundleSupervisor(
        app: 'test',
        entry: 'demo',
        journal: journal,
        key: await (await Ed25519().newKeyPair()).extractPublicKey(),
        profiles: profiles,
      );
      Future<Directory> seed(String name, int bytes) async {
        final directory = Directory(p.join(profiles.root.path, name));
        final nested = await Directory(p.join(directory.path, 'nested'))
            .create(recursive: true);
        await File(p.join(nested.path, 'private'))
            .writeAsBytes(List.filled(bytes, 255));
        return directory;
      }

      final original = await seed('original', 4);
      await seed('trial-latest', 7);
      await seed('trial-retained', 12);
      await seed('unrelated', 100);
      final state = <String, Object?>{
        'active': base64Encode(List.filled(64, 1)),
        'profile': 'trial-latest',
        'previous': base64Encode(List.filled(64, 2)),
        'previousProfile': null,
      };
      await journal.writeAsString(jsonEncode(state));
      final inventory = await supervisor.listProfiles();
      expect(inventory, [
        (name: 'original', role: ProfileRole.previous, bytes: 4),
        (name: 'trial-latest', role: ProfileRole.active, bytes: 7),
        (name: 'trial-retained', role: ProfileRole.retained, bytes: 12),
      ]);
      expect(inventory.clear, throwsUnsupportedError);
      expect(await journal.readAsString(), jsonEncode(state));
      expect(await profiles.root.list().length, 4);
      if (!Platform.isWindows) {
        final link = await Link(p.join(profiles.root.path, 'trial-link'))
            .create(original.path);
        await expectLater(
          supervisor.listProfiles(),
          throwsA(isA<RecoveryRequired>()),
        );
        await link.delete();
      }
      await original.rename(p.join(profiles.root.path, 'unselected'));
      await expectLater(
        supervisor.listProfiles(),
        throwsA(isA<RecoveryRequired>()),
      );
      expect(await journal.readAsString(), jsonEncode(state));
    },
  );

  test('profile preview estimates the selected tree without a trial', () async {
    final root = await Directory.systemTemp.createTemp('profile-preview-');
    addTearDown(() => root.delete(recursive: true));
    final key = await Ed25519().newKeyPair();
    var available = 11;
    final profiles = MigrationProfiles(
      Directory(p.join(root.path, 'profiles')),
      reserveBytes: 4,
      freeBytes: (_) async => available,
    );
    await profiles.original.create(recursive: true);
    await File(p.join(profiles.original.path, 'data'))
        .writeAsString('original');
    final journal = File(p.join(root.path, 'journal'));
    final supervisor = BundleSupervisor(
      app: 'demo',
      entry: 'app',
      key: await key.extractPublicKey(),
      journal: journal,
      profiles: profiles,
    );
    expect(await supervisor.previewProfileCopy(), (
      requiredBytes: 8,
      availableBytes: 11,
      reserveBytes: 4,
      fits: false,
    ));
    available++;
    expect((await supervisor.previewProfileCopy()).fits, isTrue);
    expect(await journal.exists(), isFalse);
    expect(await profiles.root.list().length, 1);
    final active = await profiles.root.createTemp('trial-');
    final sub = await active.createTemp('nested-');
    await File(p.join(active.path, 'a')).writeAsString('abc');
    await File(p.join(sub.path, 'b')).writeAsString('1234567');
    final state = {
      'active': base64Encode(List.filled(64, 1)),
      'profile': p.basename(active.path),
    };
    await journal.writeAsString(jsonEncode(state));
    expect(await supervisor.previewProfileCopy(), (
      requiredBytes: 10,
      availableBytes: 12,
      reserveBytes: 4,
      fits: false,
    ));
    expect(await journal.readAsString(), jsonEncode(state));
    expect(await profiles.root.list().length, 2);
    available = -1;
    await expectLater(
      supervisor.previewProfileCopy(),
      throwsA(isA<FileSystemException>()),
    );
    state['trial'] = base64Encode(List.filled(64, 2));
    await journal.writeAsString(jsonEncode(state));
    await expectLater(
      supervisor.previewProfileCopy(),
      throwsA(isA<RecoveryRequired>()),
    );
    await expectLater(
      supervisor.listProfiles(),
      throwsA(isA<RecoveryRequired>()),
    );
    expect(await journal.readAsString(), jsonEncode(state));
  });

  test(
    'the signed inventory is checked after asynchronous platform policy',
    () async {
      final root = await Directory.systemTemp.createTemp('slot-');
      addTearDown(() => root.delete(recursive: true));
      final app = await root.createTemp();
      final entry = await File(p.join(app.path, 'app'))
          .writeAsString('original');
      final key = await Ed25519().newKeyPair();
      final slot = BundleSlot(
        app,
        '1.0.1',
        await signBundle(app, 'demo', '1.0.1', 'app', key),
      );
      var change = false;
      var allow = true;
      final supervisor = BundleSupervisor(
        app: 'demo',
        entry: 'app',
        key: await key.extractPublicKey(),
        journal: File(p.join(root.path, 'journal')),
        platformCheck: (slot) async {
          if (change) await entry.writeAsString('replaced');
          return allow;
        },
      );
      await supervisor.verifySlot(slot);
      allow = false;
      await expectLater(supervisor.verifySlot(slot), throwsFormatException);
      allow = true;
      change = true;
      await expectLater(supervisor.verifySlot(slot), throwsFormatException);
    },
  );
  test(
    'a failed trial journal write discards only the unused profile copy',
    () async {
      final root = await Directory.systemTemp.createTemp('unstarted-');
      addTearDown(() => root.delete(recursive: true));
      final key = await Ed25519().newKeyPair();
      Future<BundleSlot> slot(String version) async {
        final app = await root.createTemp();
        await File(p.join(app.path, 'app')).writeAsString('fixture');
        return BundleSlot(
          app,
          version,
          await signBundle(app, 'demo', version, 'app', key),
        );
      }

      final base = await slot('1.0.0');
      final next = await slot('1.1.0');
      final store = MigrationProfiles(Directory(p.join(root.path, 'profiles')));
      await store.original.create(recursive: true);
      final data = await File(p.join(store.original.path, 'draft'))
          .writeAsString('work');
      final retained = await store.root.createTemp('trial-');
      final journal = File(p.join(root.path, 'state'));
      await Directory('${journal.path}.next').create();
      final supervisor = BundleSupervisor(
        app: 'demo',
        entry: 'app',
        journal: journal,
        key: await key.extractPublicKey(),
        profiles: store,
      );
      await expectLater(
        supervisor.run(base, next),
        throwsA(isA<RecoveryRequired>()),
      );
      expect(await data.readAsString(), 'work');
      expect(await store.root.list().map((e) => e.path).toSet(), {
        store.original.path,
        retained.path,
      });
      expect(await journal.exists(), isFalse);
    },
  );

  test('manual rollback requires the recorded predecessor, profile and exclusive ownership', () async {
    final root = await Directory.systemTemp.createTemp('manual-recovery-');
    addTearDown(() => root.delete(recursive: true));
    final app = await root.createTemp();
    final entry = await File(p.join(app.path, 'app')).writeAsString('valid');
    final key = await Ed25519().newKeyPair();
    Future<BundleSlot> slot(String version) async => BundleSlot(
      app,
      version,
      await signBundle(app, 'demo', version, 'app', key),
    );
    final base = await slot('1.1.0');
    final next = await slot('1.2.0');
    final unrelated = await slot('1.0.0');
    final journal = File(p.join(root.path, 'journal.json'));
    final store = MigrationProfiles(Directory(p.join(root.path, 'profiles')));
    await store.original.create(recursive: true);
    final saved = await store.root.createTemp('trial-');
    final active = await store.root.createTemp('trial-');
    final savedData = await File(p.join(saved.path, 'edit'))
        .writeAsString('my work');
    final activeData = await File(p.join(active.path, 'edit'))
        .writeAsString('latest work');
    final allow = Completer<void>();
    final entered = Completer<void>();
    final supervisor = BundleSupervisor(
      app: 'demo',
      entry: 'app',
      journal: journal,
      key: await key.extractPublicKey(),
      profiles: store,
      platformCheck: (value) async {
        if (!entered.isCompleted) entered.complete();
        await allow.future;
        return true;
      },
    );
    final valid = {
      'active': next.signature,
      'previous': base.signature,
      'profile': p.basename(active.path),
      'previousProfile': p.basename(saved.path),
    };
    final malformed = [
      {...valid}..remove('previous'),
      {...valid, 'previous': unrelated.signature},
      {...valid, 'trial': unrelated.signature},
      {...valid, 'previousProfile': p.basename(active.path)},
    ];
    for (final state in malformed) {
      await journal.writeAsString(jsonEncode(state));
      await expectLater(
        supervisor.rollbackConfirmed(base, next),
        throwsA(isA<RecoveryRequired>()),
      );
      expect(jsonDecode(await journal.readAsString()), state);
    }
    expect(entered.isCompleted, isFalse);
    await journal.writeAsString(jsonEncode(valid));
    await entry.writeAsString('invalid');
    final rollback = supervisor.rollbackConfirmed(base, next);
    await entered.future;
    await expectLater(
      supervisor.rollbackConfirmed(base, next),
      throwsA(isA<RecoveryRequired>()),
    );
    allow.complete();
    await expectLater(rollback, throwsA(isA<RecoveryRequired>()));
    expect(jsonDecode(await journal.readAsString()), valid);
    await entry.writeAsString('valid');
    final relocated = await saved.rename(p.join(root.path, 'missing'));
    await expectLater(
      supervisor.rollbackConfirmed(base, next),
      throwsA(isA<RecoveryRequired>()),
    );
    expect(jsonDecode(await journal.readAsString()), valid);
    await expectLater(
      supervisor.previewRollback(base, next),
      throwsA(isA<RecoveryRequired>()),
    );
    await relocated.rename(saved.path);
    final preview = await supervisor.previewRollback(base, next);
    expect(preview, (
      currentVersion: '1.2.0',
      rollbackVersion: '1.1.0',
      restoresProfile: true,
    ));
    expect(jsonDecode(await journal.readAsString()), valid);
    await entry.writeAsString('invalid after approval');
    await expectLater(
      supervisor.rollbackConfirmed(base, next),
      throwsA(isA<RecoveryRequired>()),
    );
    expect(jsonDecode(await journal.readAsString()), valid);
    await entry.writeAsString('valid');
    await supervisor.rollbackConfirmed(base, next);
    final restored = jsonDecode(await journal.readAsString());
    expect(restored, {
      'active': base.signature,
      'rejected': next.signature,
      'profile': p.basename(saved.path),
    });
    expect(await savedData.readAsString(), 'my work');
    expect(await activeData.readAsString(), 'latest work');
    await expectLater(
      supervisor.rollbackConfirmed(base, next),
      throwsA(isA<RecoveryRequired>()),
    );
  });
}
