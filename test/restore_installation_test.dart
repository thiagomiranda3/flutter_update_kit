import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root, prepared;
  late BundleSlot base, next;
  late BundleSupervisor supervisor;
  late File draft, journal;
  var denyFinal = false;
  File entry(Directory dir) => File(p.join(dir.path, 'runner'));
  Future<InstallationReport> inspect() =>
      supervisor.inspectInstallations(base, next);
  Future<Directory?> restore(InstallationReport expected) =>
      supervisor.restoreSelectedInstallation(
        base,
        next,
        expected: expected,
        replacement: prepared,
      );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('restore-');
    final key = await Ed25519().newKeyPair();
    Future<BundleSlot> slot(String version) async {
      final dir = await root.createTemp('slot-');
      await entry(dir).writeAsString(version);
      return BundleSlot(
        dir,
        version,
        await signBundle(dir, 'demo', version, 'runner', key),
      );
    }

    denyFinal = false;
    base = await slot('1.0.0');
    next = await slot('2.0.0');
    prepared = await root.createTemp('prepared-');
    await entry(next.root).copy(entry(prepared).path);
    await entry(next.root).writeAsString('damaged');
    await base.root.delete(recursive: true);
    final data = await root.createTemp('profile-');
    draft = await File(p.join(data.path, 'draft')).writeAsString('retained');
    journal = await File(p.join(root.path, 'journal'))
        .writeAsString(jsonEncode({'active': next.signature}));
    supervisor = BundleSupervisor(
      app: 'demo',
      entry: 'runner',
      key: await key.extractPublicKey(),
      journal: journal,
      profiles: MigrationProfiles(data),
      platformCheck: (slot) async =>
          !denyFinal ||
          slot.root != next.root ||
          await entry(slot.root).readAsString() != '2.0.0',
    );
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  test('restore the selected release only, retain the broken tree, journal and user data', () async {
    final original = await journal.readAsString();
    final before = await inspect();
    expect(before.base, SlotIntegrity.missing);
    expect(before.candidate, SlotIntegrity.invalid);
    final archive = await restore(before);
    expect(await entry(archive!).readAsString(), 'damaged');
    expect((await inspect()).candidate, SlotIntegrity.verified);
    expect(await base.root.exists(), isFalse);
    expect(await draft.readAsString(), 'retained');
    expect(await journal.readAsString(), original);
    await expectLater(restore(before), throwsA(isA<RecoveryRequired>()));
  });
  test('refuse another payload and changed selection', () async {
    final before = await inspect();
    await entry(prepared).writeAsString('another release');
    await expectLater(restore(before), throwsFormatException);
    await journal.writeAsString(jsonEncode({'active': base.signature}));
    await expectLater(restore(before), throwsA(isA<RecoveryRequired>()));
    expect(await entry(next.root).readAsString(), 'damaged');
  });
  test(
    'a repair interrupted between renames requires fresh confirmation',
    () async {
      final before = await inspect();
      final record = await journal.readAsBytes();
      final folder = await root.createTemp('.retained-');
      final retained = await next.root.rename(p.join(folder.path, 'damaged'));
      await expectLater(restore(before), throwsA(isA<RecoveryRequired>()));
      final confirmed = await inspect();
      expect(confirmed.candidate, SlotIntegrity.missing);
      expect(confirmed.selected, JournalSelection.candidate);
      expect(await restore(confirmed), isNull);
      expect((await inspect()).candidate, SlotIntegrity.verified);
      expect(await entry(retained).readAsString(), 'damaged');
      expect(await journal.readAsBytes(), record);
      expect(await draft.readAsString(), 'retained');
    },
  );
  test(
    'do not revive a rejected candidate or infer an unknown selection',
    () async {
      for (final state in [
        {'active': next.signature, 'rejected': next.signature},
        {'active': base64Encode(List.filled(64, 0))},
      ]) {
        await journal.writeAsString(jsonEncode(state));
        final report = await inspect();
        expect(repairTarget(report, base, next), isNull);
        await expectLater(restore(report), throwsA(isA<RecoveryRequired>()));
        expect(await entry(prepared).readAsString(), '2.0.0');
        expect(await entry(next.root).readAsString(), 'damaged');
      }
    },
  );
  test('post-move platform veto rolls the rename back', () async {
    denyFinal = true;
    await expectLater(restore(await inspect()), throwsFormatException);
    expect(await entry(prepared).readAsString(), '2.0.0');
    expect(await entry(next.root).readAsString(), 'damaged');
    expect(await draft.readAsString(), 'retained');
  });
  test('reject overlapping profiles and unresolved journals', () async {
    final before = await inspect();
    prepared = draft.parent;
    await expectLater(restore(before), throwsA(isA<RecoveryRequired>()));
    for (final value in [
      'broken',
      jsonEncode({'active': base.signature, 'trial': next.signature}),
    ]) {
      await journal.writeAsString(value);
      await expectLater(
        restore(await inspect()),
        throwsA(isA<RecoveryRequired>()),
      );
    }
    expect(await draft.readAsString(), 'retained');
  });
  test('restore a missing directory without inventing a profile or selecting another slot', () async {
    await next.root.delete(recursive: true);
    final before = await inspect();
    expect(before.candidate, SlotIntegrity.missing);
    expect(await restore(before), isNull);
    expect((await inspect()).candidate, SlotIntegrity.verified);
    expect(await draft.readAsString(), 'retained');
  });
}
