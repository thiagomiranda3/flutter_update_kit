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
  for (final scenario in [
    'late',
    'healthy',
    'interrupted',
    'both',
    'repeated',
    'badJournal',
  ]) {
    final root = Directory('$storage/migration-$scenario');
    final profiles = MigrationProfiles(root);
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
