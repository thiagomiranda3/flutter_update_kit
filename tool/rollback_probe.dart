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
    if (result.exitCode != 0 || result.rolledBack != (scenario != 'healthy')) {
      throw StateError('$scenario: $result');
    }
    stdout.writeln('$scenario: $result');
  }

  if (!first.contains('base-slot')) return;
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
