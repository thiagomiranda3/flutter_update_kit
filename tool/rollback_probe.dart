// Exercise the external launcher against two unpacked, disposable releases.
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/supervisor.dart';

Future<void> main(List<String> args) async {
  final [first, second, entry, storage] = args;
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
  for (final scenario in ['crash', 'hang', 'healthy', 'repeat', 'corrupt']) {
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
}
