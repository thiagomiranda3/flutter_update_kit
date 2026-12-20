// Invoke the compiled launcher in a separate process against disposable
// signed slot_child builds. Production platform trust remains enabled.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  final [launcher, first, second] = args;
  final temp = await Directory.systemTemp.createTemp('kit cli ');
  try {
    final journal = File(p.join(temp.path, 'journal.json'));
    final config = File(p.join(temp.path, 'settings.json'));
    final key = await Ed25519().newKeyPair();
    final entry = p.join(
      'bin',
      Platform.isWindows ? 'slot_child.exe' : 'slot_child',
    );
    Future<Map<String, String>> slot(String path, String version) async {
      final root = Directory(path).absolute;
      return {
        'directory': root.path,
        'version': version,
        'signature': await signBundle(root, 'probe', version, entry, key),
      };
    }

    final base = await slot(first, '1.0.0');
    final candidate = await slot(second, '1.1.0');
    final profiles = MigrationProfiles(
      Directory(p.join(temp.path, 'profiles')),
    );
    await profiles.original.create(recursive: true);
    final original = await File(p.join(profiles.original.path, 'data'))
        .writeAsString('original');
    await config.writeAsString(
      jsonEncode({
        'app': 'probe',
        'certificate': '0' * 40,
        'entry': entry,
        'base': base,
        'candidate': candidate,
        'profiles': profiles.root.path,
        'profileReserveBytes': 10,
        'journal': journal.path,
        'publicKey': base64Encode((await key.extractPublicKey()).bytes),
      }),
    );

    Future<String> invoke({
      bool inspect = false,
      bool inventory = false,
      bool estimate = false,
      bool preview = false,
      bool rollback = false,
      int expected = 0,
      String? reason,
    }) async {
      final result = await Process.run(
        launcher,
        [
          if (inspect) '--check-installations',
          if (inventory) '--list-profiles',
          if (estimate) '--check-profile',
          if (preview) '--check-rollback',
          if (rollback) '--rollback-confirmed',
          config.path,
        ],
        environment: {'GETMAN_TRIAL': 'healthy'},
      ).timeout(const Duration(seconds: 30));
      if (result.exitCode != expected ||
          (reason != null && !result.stderr.toString().contains(reason))) {
        throw StateError(
          'Launcher returned ${result.exitCode}: ${result.stderr}',
        );
      }
      return result.stdout.toString();
    }

    final lock = await File('${journal.path}.lock').open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.exclusive);
      await invoke(inspect: true, expected: 78, reason: 'launcher lock');
      await invoke(inventory: true, expected: 78, reason: 'launcher lock');
      await invoke(estimate: true, expected: 78, reason: 'launcher lock');
      await invoke(rollback: true, expected: 78, reason: 'launcher lock');
      await invoke(preview: true, expected: 78, reason: 'launcher lock');
      if (await journal.exists()) throw StateError('Contender wrote a journal');
    } finally {
      await lock.close();
    }
    await invoke(
      rollback: true,
      expected: 78,
      reason: 'No matching confirmed upgrade',
    );
    stdout.writeln(
      'Compiled launcher refused concurrent and unconfirmed rollback',
    );
    final snapshot = jsonDecode(await invoke(inventory: true)) as List;
    if (snapshot.single['role'] != 'active' ||
        snapshot.single['name'] != 'original' ||
        snapshot.single['bytes'] != 8) {
      throw StateError('Unexpected initial profile inventory');
    }
    final estimate = jsonDecode(await invoke(estimate: true));
    if (estimate['requiredBytes'] != 8 ||
        estimate['reserveBytes'] != 10 ||
        estimate['availableBytes'] < 18 ||
        estimate['fits'] != true ||
        await journal.exists() ||
        await profiles.root.list().length != 1) {
      throw StateError('Invalid profile estimate or premature migration');
    }
    stdout.writeln('Measured a profile without launching either child');
    final health = jsonDecode(await invoke(inspect: true));
    final expectedStatus = Platform.isLinux ? 'verified' : 'invalid';
    if (health['base'] != expectedStatus ||
        health['candidate'] != expectedStatus ||
        health['selected'] != 'initial' ||
        health['candidateRejected'] != false ||
        health['interruptedTrial'] != false ||
        await journal.exists()) {
      throw StateError('Incorrect offline slot diagnostics: $health');
    }
    stdout.writeln('Verified both slot reports without launching the app');
    if (!Platform.isLinux) return;
    // The unsigned macOS and Windows fixtures cannot pass distribution trust.
    await invoke();
    final accepted = jsonDecode(await journal.readAsString());
    final saved = File(p.join(profiles.root.path, accepted['profile'], 'data'));
    if (accepted['active'] != candidate['signature'] ||
        await saved.readAsString() != 'migrated') {
      throw StateError('CLI missed the first upgrade');
    }
    final before = await journal.readAsString();
    final preview = jsonDecode(await invoke(preview: true));
    if (preview['currentVersion'] != '1.1.0' ||
        preview['rollbackVersion'] != '1.0.0' ||
        preview['restoresProfile'] != true ||
        await journal.readAsString() != before) {
      throw StateError('Invalid rollback preview');
    }
    stdout.writeln('Verified rollback preview without changing the journal');
    await invoke(rollback: true);
    await invoke();
    await invoke(
      rollback: true,
      expected: 78,
      reason: 'No matching confirmed upgrade',
    );
    final kept = jsonDecode(await invoke(inventory: true)) as List;
    if (kept.length != 2 ||
        kept.first['role'] != 'active' ||
        kept.last['role'] != 'retained' ||
        kept.last['name'] != accepted['profile']) {
      throw StateError('Lost migrated profile in inventory');
    }
    final report = jsonDecode(await invoke(inspect: true));
    if (report['selected'] != 'base' || report['candidateRejected'] != true) {
      throw StateError('Missing rejection in slot report');
    }
    final state = jsonDecode(await journal.readAsString());
    if (state['active'] != base['signature'] ||
        state['rejected'] != candidate['signature'] ||
        state['profile'] != null ||
        await original.readAsString() != 'original' ||
        await saved.readAsString() != 'migrated') {
      throw StateError('CLI changed the wrong profile');
    }
    stdout.writeln(
      'Compiled launcher restored the signed base and retained migrated data',
    );

    // Start a fresh installation. Interrupt only this test's child process
    // and leave a torn scratch journal beside the durable trial record.
    final interrupted = File(p.join(temp.path, 'interrupted.json'));
    final marker = File(p.join(temp.path, 'migration'));
    final settings = jsonDecode(await config.readAsString());
    settings['journal'] = interrupted.path;
    await config.writeAsString(jsonEncode(settings));
    final process = await Process.start(
      launcher,
      [config.path],
      environment: {
        'GETMAN_TRIAL': 'interruptedMigration',
        'TEST_MIGRATION': marker.path,
      },
      mode: ProcessStartMode.inheritStdio,
    );
    Future<void> waitFor(File signal) async {
      for (var attempt = 0; attempt < 300; attempt++) {
        if (await signal.exists()) return;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      throw StateError('Missing migration signal');
    }

    try {
      await waitFor(marker);
      if (!process.kill(ProcessSignal.sigkill) ||
          await process.exitCode.timeout(const Duration(seconds: 10)) != -9) {
        throw StateError('Launcher did not stop during the trial');
      }
    } finally {
      await File('${marker.path}.stop').writeAsString('stop');
    }
    await waitFor(File('${marker.path}.done'));
    final trial = jsonDecode(await interrupted.readAsString());
    final migrated = File(await marker.readAsString());
    if (trial['trial'] != candidate['signature'] ||
        trial['active'] != base['signature'] ||
        !p.isWithin(profiles.root.absolute.path, migrated.path) ||
        migrated.path == saved.path ||
        await migrated.readAsString() != 'migrated') {
      throw StateError('Missing interrupted trial');
    }
    final scratch = File('${interrupted.path}.next');
    await scratch.writeAsString('{"active":', flush: true);
    final pending = jsonDecode(await invoke(inspect: true));
    if (pending['interruptedTrial'] != true ||
        pending['selected'] != 'base' ||
        await scratch.readAsString() != '{"active":') {
      throw StateError('Prematurely recovered the interrupted trial');
    }
    await invoke();
    final recovered = jsonDecode(await interrupted.readAsString());
    if (recovered['active'] != base['signature'] ||
        recovered['rejected'] != candidate['signature'] ||
        recovered.containsKey('trial') ||
        recovered['profile'] != null ||
        await scratch.exists() ||
        await original.readAsString() != 'original' ||
        await migrated.readAsString() != 'migrated') {
      throw StateError('Interrupted migration changed the confirmed profile');
    }
    stdout.writeln(
      'Recovered after launcher interruption and a torn scratch journal',
    );
  } finally {
    await temp.delete(recursive: true);
  }
}
