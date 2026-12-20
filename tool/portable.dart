// Compile as a standalone executable and distribute outside the sealed tree.
// The launcher, portable.json and writable installation are trusted locally.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/portable.dart';
import 'package:flutter_update_kit/preflight.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  if (args.isNotEmpty && (args.length != 4 || args.first != '--stage')) {
    stderr.writeln('portable [--stage EXTRACTED VERSION SIGNATURE]');
    exitCode = 64;
    return;
  }
  try {
    final root = File(Platform.resolvedExecutable).parent;
    final file = File(p.join(root.path, 'portable.json'));
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() > 4096) {
      throw const FormatException();
    }
    final config =
        jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    final entry = config['entry'] as String;
    final installation = PortableInstallation(
      root: root,
      app: config['app'],
      entry: entry,
      version: config['version'],
      signature: config['signature'],
      reserveBytes: config['reserveBytes'] ?? 0,
      key: SimplePublicKey(
        base64Decode(config['publicKey']),
        type: KeyPairType.ed25519,
      ),
      platformCheck: (slot) async {
        if (Platform.isLinux) return true;
        if (!Platform.isWindows || !entry.toLowerCase().endsWith('.exe')) {
          return false;
        }
        return windowsDistributionTrust(
          File(p.join(slot.root.path, entry)),
          config['certificate'],
        );
      },
    );
    if (args.isNotEmpty) {
      await installation.stage(Directory(args[1]), args[2], args[3]);
      stdout.writeln('Verified portable update staged for the next launch.');
    } else {
      exitCode = (await installation.run()).exitCode;
    }
  } on RecoveryRequired catch (error) {
    stderr.writeln(error);
    exitCode = 78;
  } on Object {
    stderr.writeln(
      'Check the portable layout, signatures, permissions and available storage.',
    );
    exitCode = 1;
  }
}
