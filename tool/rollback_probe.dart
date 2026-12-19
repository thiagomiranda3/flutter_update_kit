// Exercise the external launcher against two unpacked, disposable releases.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/supervisor.dart';

Future<void> main(List<String> args) async {
  final [first, second, rawEntry, storage] = args;
  final entry = rawEntry.replaceAll('/', Platform.pathSeparator);
  final key = await Ed25519().newKeyPair();
  Future<BundleSlot> seal(String path, String version) async {
    final root = Directory(path);
    return BundleSlot(
      root,
      version,
      await signBundle(root, 'probe', version, entry, key),
    );
  }

  final base = await seal(first, '1.0.0');
  final candidate = await seal(second, '1.0.1');
  for (final scenario in [
    'crash',
    'hang',
    'late',
    'healthy',
    'repeat',
    'corrupt',
    if (first.contains('base-slot')) ...['noisy', 'embedded'],
  ]) {
    final test = scenario == 'repeat' ? 'crash' : scenario;
    final supervisor = BundleSupervisor(
      app: 'probe',
      entry: entry,
      journal: File('$storage/$test.json'),
      key: await key.extractPublicKey(),
      timeout: const Duration(seconds: 8),
    );
    final slot = scenario == 'corrupt'
        ? BundleSlot(candidate.root, candidate.version, base.signature)
        : candidate;
    final result = await supervisor.run(
      base,
      slot,
      environment: {'GETMAN_TRIAL': scenario},
    );
    final expectRecovery = scenario != 'healthy' && scenario != 'noisy';
    if (result.exitCode != 0 || result.rolledBack != expectRecovery) {
      throw StateError('$scenario: $result');
    }
    stdout.writeln('$scenario: $result');
  }

  if (!first.contains('base-slot')) return;
  // A live child can pass probation after the journal becomes unwritable.
  // The launcher must retain ownership until that child has finished.
  final blocked = File('$storage/blocked.json').absolute;
  final persistence = BundleSupervisor(
    app: 'probe',
    entry: entry,
    journal: blocked,
    key: await key.extractPublicKey(),
    probation: Duration.zero,
  );
  try {
    await persistence.run(
      base,
      candidate,
      environment: {
        'GETMAN_TRIAL': 'blockedJournal',
        'TEST_JOURNAL': blocked.path,
      },
    );
    throw StateError('Expected a failed confirmation');
  } on RecoveryRequired {
    final state = jsonDecode(await blocked.readAsString());
    if (!await File('${blocked.path}.finished').exists() ||
        state['active'] != base.signature ||
        state['trial'] != candidate.signature) {
      throw StateError('Launcher released ownership before child exit');
    }
  }
  await Directory('${blocked.path}.next').delete();
  if (!(await persistence.run(base, candidate)).rolledBack) {
    throw StateError('Interrupted confirmation did not recover');
  }
  stdout.writeln(
    'Retained ownership after failed confirmation until child exit',
  );
  // Rotate back to the first physical slot for the third signed build.
  // The middle build must recover its own data after a confirmed crash.
  final chain = Directory('$storage/chain');
  final profiles = MigrationProfiles(chain);
  await profiles.original.create(recursive: true);
  final original = await File('${profiles.original.path}/data')
      .writeAsString('original');
  final journal = File('${chain.path}/state.json');
  final manager = BundleSupervisor(
    app: 'probe',
    entry: entry,
    journal: journal,
    key: await key.extractPublicKey(),
    profiles: profiles,
  );
  Future<File> selected() async {
    final state = jsonDecode(await journal.readAsString());
    return File('${chain.path}/${state['profile']}/data');
  }

  final middle = await manager.run(
    base,
    candidate,
    environment: {'GETMAN_TRIAL': 'healthy'},
  );
  if (middle.rolledBack) throw StateError('First migration failed');
  final saved = await selected();
  if (await saved.readAsString() != 'migrated') {
    throw StateError('Missing first migration');
  }
  await saved.writeAsString('saved-v2', flush: true);
  final beforeFailure = await journal.readAsString();
  final unavailable = BundleSupervisor(
    app: 'probe',
    entry: entry,
    journal: journal,
    key: await key.extractPublicKey(),
    profiles: profiles,
    platformCheck: (slot) async {
      if (slot.signature == candidate.signature) {
        throw const FileSystemException('Temporarily locked');
      }
      return true;
    },
  );
  try {
    await unavailable.run(base, candidate);
    throw StateError('Read failure replaced a confirmed profile');
  } on RecoveryRequired {
    if (await journal.readAsString() != beforeFailure ||
        await saved.readAsString() != 'saved-v2') {
      throw StateError('Read failure changed the selection');
    }
  }
  stdout.writeln(
    'Preserved the confirmed installation across a transient read failure',
  );
  final third = await seal(first, '1.0.2');
  final newest = await manager.run(
    candidate,
    third,
    environment: {'GETMAN_TRIAL': 'upgradeAgain'},
  );
  final latest = await selected();
  if (newest.rolledBack || await latest.readAsString() != 'migrated-v3') {
    throw StateError('Second migration failed');
  }
  final restored = await manager.run(
    candidate,
    third,
    environment: {'GETMAN_TRIAL': 'failedAfterConfirm'},
  );
  if (!restored.rolledBack ||
      restored.version != candidate.version ||
      (await selected()).path != saved.path ||
      await saved.readAsString() != 'saved-v2' ||
      await original.readAsString() != 'original' ||
      await latest.readAsString() != 'migrated-v3') {
    throw StateError('Recovery selected the wrong profile after two upgrades');
  }
  stdout.writeln(
    'Restored the second version and its saved work after a third-version crash',
  );
  // Repeat the signed selection with an independent journal and explicit
  // consent, without forcing a child crash or editing the auto-recovery log.
  final manualFile = File('$storage/manual.json');
  final manual = BundleSupervisor(
    app: 'probe',
    entry: entry,
    journal: manualFile,
    key: await key.extractPublicKey(),
    profiles: profiles,
  );
  final approved = await manual.run(
    base,
    candidate,
    environment: {'GETMAN_TRIAL': 'healthy'},
  );
  if (approved.rolledBack) throw StateError('Manual trial failed');
  final upgraded = jsonDecode(await manualFile.readAsString());
  final retained = File('${chain.path}/${upgraded['profile']}/data');
  await manual.rollbackConfirmed(base, candidate);
  final offline = await manual.run(
    base,
    candidate,
    environment: {'GETMAN_TRIAL': 'healthy'},
  );
  if (!offline.rolledBack ||
      offline.version != base.version ||
      await original.readAsString() != 'original' ||
      await retained.readAsString() != 'migrated') {
    throw StateError('Manual recovery did not preserve both profiles');
  }
  stdout.writeln('Manually restored the exact base and retained both profiles');
  final damaged = File('$storage/unusable.json');
  final guarded = BundleSupervisor(
    app: 'probe',
    entry: entry,
    journal: damaged,
    key: await key.extractPublicKey(),
    platformCheck: (_) async =>
        throw StateError('Damaged state reached launch'),
  );
  for (final text in [
    '{}',
    '[]',
    ' ' * 65537,
    jsonEncode({'active': base.signature, 'trial': true}),
    jsonEncode({'active': base.signature, 'previousProfile': '../lost'}),
    jsonEncode({
      'active': base.signature,
      'failures': {candidate.signature: '1'},
    }),
  ]) {
    await damaged.writeAsString(text);
    try {
      await guarded.run(base, candidate);
      throw StateError('Damaged journal accepted');
    } on RecoveryRequired {
      if (await damaged.readAsString() != text) {
        throw StateError('Journal was overwritten');
      }
    }
  }
  stdout.writeln('Rejected malformed recovery journals before launch');
  for (final scenario in [
    'late',
    'healthy',
    'interrupted',
    'both',
    'repeated',
    'badJournal',
    'lowSpace',
    'copyFailed',
  ]) {
    final root = Directory('$storage/migration-$scenario');
    var retry = false;
    final profiles = MigrationProfiles(
      root,
      reserveBytes: 10,
      freeBytes: (_) async {
        if (scenario == 'copyFailed' && !retry) {
          throw const FileSystemException('Disk error');
        }
        if (scenario == 'lowSpace' && !retry) return 17;
        return 18;
      },
    );
    await profiles.original.create(recursive: true);
    final original = await File('${profiles.original.path}/data')
        .writeAsString('original');
    final journal = File('${root.path}/state.json');
    if (scenario == 'interrupted') {
      await journal.writeAsString(
        jsonEncode({'active': base.signature, 'trial': candidate.signature}),
      );
    }
    if (scenario == 'badJournal') await journal.writeAsString('{');
    final supervisor = BundleSupervisor(
      app: 'probe',
      entry: entry,
      journal: journal,
      key: await key.extractPublicKey(),
      profiles: profiles,
      failureLimit: scenario == 'repeated' ? 2 : 1,
    );
    Future<LaunchResult> launch() => supervisor.run(
      base,
      candidate,
      environment: {'GETMAN_TRIAL': scenario == 'repeated' ? 'late' : scenario},
    );
    if (['both', 'badJournal', 'repeated'].contains(scenario)) {
      try {
        await launch();
        throw StateError('Expected failure for $scenario');
      } on RecoveryRequired {
        if (scenario != 'repeated') continue;
      }
    }
    final result = await launch();
    if (await original.readAsString() != 'original' ||
        result.rolledBack != (scenario != 'healthy')) {
      throw StateError('Migration isolation failed: $scenario');
    }
    if (scenario == 'lowSpace' || scenario == 'copyFailed') {
      if (await journal.exists() ||
          await root.list().any(
            (node) =>
                node is Directory &&
                node.absolute.path != profiles.original.path,
          )) {
        throw StateError('A failed snapshot consumed a trial');
      }
      retry = true;
      final retried = await launch();
      if (retried.rolledBack || await original.readAsString() != 'original') {
        throw StateError('Snapshot retry failed');
      }
    }
    if (scenario == 'healthy') {
      final state = jsonDecode(await journal.readAsString());
      if (await File('${root.path}/${state['profile']}/data').readAsString() !=
          'migrated') {
        throw StateError('Missing migrated data');
      }
    }
    stdout.writeln('$scenario: $result');
  }
}
