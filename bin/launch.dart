// Build this as a separate executable. Provision the configuration alongside
// the launcher, protected by the same local permissions. Never use a feed URL.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/preflight.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  final rollback = args.length == 2 && args.first == '--rollback-confirmed';
  final preview = args.length == 2 && args.first == '--check-rollback';
  final inspect = args.length == 2 && args.first == '--check-installations';
  final inventory = args.length == 2 && args.first == '--list-profiles';
  final estimate = args.length == 2 && args.first == '--check-profile';
  final launch = args.length == 1 && !args.single.startsWith('--');
  if (!rollback && !preview && !estimate && !inventory && !inspect && !launch) {
    stderr.writeln(
      'launch [--check-installations|--list-profiles|--check-profile|--check-rollback|--rollback-confirmed] trusted-local-config.json',
    );
    exitCode = 64;
    return;
  }
  final config =
      jsonDecode(await File(args.last).readAsString()) as Map<String, dynamic>;
  String absolute(String path) {
    if (!p.isAbsolute(path)) {
      throw const FormatException('Expected absolute local path');
    }
    return path;
  }

  final entry = config['entry'] as String;
  if (p.isAbsolute(entry) ||
      p.normalize(entry) != entry ||
      p.split(entry).contains('..')) {
    throw const FormatException('Invalid relative entry');
  }
  BundleSlot slot(Map data) => BundleSlot(
    Directory(absolute(data['directory'])),
    data['version'],
    data['signature'],
  );
  final base = slot(config['base']);
  final candidate = slot(config['candidate']);
  final journal = File(absolute(config['journal']));
  final profile = config['profiles'] as String?;
  final paths = [
    base.root.path,
    candidate.root.path,
    journal.path,
    if (profile != null) absolute(profile),
  ];
  for (final a in paths.indexed) {
    for (final b in paths.skip(a.$1 + 1)) {
      if (p.equals(a.$2, b) || p.isWithin(a.$2, b) || p.isWithin(b, a.$2)) {
        throw const FormatException(
          'Keep slots, profiles and journal independent',
        );
      }
    }
  }
  final supervisor = BundleSupervisor(
    app: config['app'],
    entry: entry,
    journal: journal,
    key: SimplePublicKey(
      base64Decode(config['publicKey']),
      type: KeyPairType.ed25519,
    ),
    profiles: profile == null
        ? null
        : MigrationProfiles(
            Directory(profile),
            freeBytes: availableBytes,
            reserveBytes: config['profileReserveBytes'] ?? 0,
          ),
    failureLimit: config['failureLimit'] ?? 1,
    platformCheck: (slot) async {
      if (Platform.isMacOS) return macDistributionTrust(slot.root);
      if (Platform.isWindows) {
        return windowsDistributionTrust(
          File(p.join(slot.root.path, entry)),
          config['certificate'],
        );
      }
      return Platform.isLinux;
    },
  );
  try {
    if (inspect) {
      final report = await supervisor.inspectInstallations(base, candidate);
      stdout.writeln(
        jsonEncode({
          'base': report.base.name,
          'candidate': report.candidate.name,
          'selected': report.selected.name,
          'interruptedTrial': report.interruptedTrial,
          'candidateRejected': report.candidateRejected,
        }),
      );
      return;
    }
    if (inventory) {
      if (profile == null) {
        throw const RecoveryRequired('Missing profile configuration');
      }
      final items = await supervisor.listProfiles();
      stdout.writeln(
        jsonEncode([
          for (final item in items)
            {'name': item.name, 'role': item.role.name, 'bytes': item.bytes},
        ]),
      );
      return;
    }
    if (estimate) {
      if (profile == null) {
        throw const RecoveryRequired('Missing profile configuration');
      }
      final result = await supervisor.previewProfileCopy();
      stdout.writeln(
        jsonEncode({
          'requiredBytes': result.requiredBytes,
          'availableBytes': result.availableBytes,
          'reserveBytes': result.reserveBytes,
          'fits': result.fits,
        }),
      );
      return;
    }
    if (preview) {
      final result = await supervisor.previewRollback(base, candidate);
      stdout.writeln(
        jsonEncode({
          'currentVersion': result.currentVersion,
          'rollbackVersion': result.rollbackVersion,
          'restoresProfile': result.restoresProfile,
        }),
      );
      return;
    }
    if (rollback) {
      await supervisor.rollbackConfirmed(base, candidate);
      stdout.writeln(
        'Selected the previous verified installation for next launch',
      );
      return;
    }
    final result = await supervisor.run(base, candidate);
    exitCode = result.exitCode;
  } on RecoveryRequired catch (error) {
    stderr.writeln(error);
    exitCode = 78;
  }
}
