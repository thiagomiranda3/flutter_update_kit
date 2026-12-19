// Offline signing tool. The private seed is read from stdin, never argv.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

Future<void> main(List<String> args) async {
  if (args.length == 1 && args.first == 'keygen') {
    if (stdout.hasTerminal) {
      throw StateError('Redirect stdout to a protected key file');
    }
    final pair = await Ed25519().newKeyPair();
    stderr.writeln(
      'Public key: ${base64Encode((await pair.extractPublicKey()).bytes)}',
    );
    stdout.writeln(base64Encode(await pair.extractPrivateKeyBytes()));
    return;
  }
  if (args.length != 2 || args.first != 'sign') {
    stderr.writeln(
      'update_kit keygen > private.key\nupdate_kit sign release.json < private.key > update.json',
    );
    exitCode = 64;
    return;
  }
  final config =
      jsonDecode(await File(args.last).readAsString()) as Map<String, dynamic>;
  Future<Artifact?> asset(String field) async {
    final path = config[field] as String?;
    return path == null
        ? null
        : await Artifact.fromFile(
            File(path),
            differential:
                config['differential'] == true && field == 'installer',
          );
  }

  final release = Release(
    app: config['app'],
    channel: config['channel'],
    target: config['target'],
    version: config['version'],
    rollout: config['rollout'] ?? 100,
    notes: config['notes'] ?? '',
    abi: config['abi'],
    module: await asset('module'),
    installer: await asset('installer'),
    sparkle: config['sparkle'] ?? false,
  );
  final secret = await stdin.transform(utf8.decoder).join();
  final key = await Ed25519().newKeyPairFromSeed(base64Decode(secret.trim()));
  stdout.writeln(await release.sign(key));
}
