// Offline signing tool. The private seed is read from stdin, never argv.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/aot_patch.dart';
import 'package:flutter_update_kit/aot_plan.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/pack.dart';
import 'package:flutter_update_kit/runner_patch.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  if (args.isNotEmpty && args.first == 'runner-patch') {
    final adaptive = args.length == 10 && args.last == '--adaptive';
    if ((!adaptive && args.length != 9) || stdin.hasTerminal) {
      throw ArgumentError(
        'runner-patch windows|linux APP ENTRY BASE_DIR NEXT_DIR BASE_VERSION NEXT_VERSION OUT [--adaptive] < seed',
      );
    }
    final seed = await stdin.transform(utf8.decoder).join();
    final patch = await buildRunnerPatch(
      target: args[1],
      adaptive: adaptive,
      app: args[2],
      entry: args[3],
      installed: Directory(args[4]),
      updated: Directory(args[5]),
      current: args[6],
      version: args[7],
      signer: await Ed25519().newKeyPairFromSeed(base64Decode(seed.trim())),
    );
    final file = await File(args[8]).create(exclusive: true);
    await file.writeAsBytes(patch, flush: true);
    stdout.writeln('Signed runner patch (${patch.length} bytes)');
    return;
  }
  if (args.isNotEmpty && args.first == 'aot-patch') {
    final adaptive = args.length == 6 && args.last == '--adaptive';
    if ((!adaptive && args.length != 5) || stdin.hasTerminal) {
      throw ArgumentError(
        'aot-patch BASE.app NEXT.app SEQUENCE OUT [--adaptive] < seed',
      );
    }
    final seed = await stdin.transform(utf8.decoder).join();
    final patch = await buildMacAotPatch(
      installed: Directory(args[1]),
      updated: Directory(args[2]),
      sequence: int.parse(args[3]),
      adaptive: adaptive,
      signer: await Ed25519().newKeyPairFromSeed(base64Decode(seed.trim())),
    );
    final file = await File(args[4]).create(exclusive: true);
    await file.writeAsBytes(patch, flush: true);
    final codec = ascii.decode(patch.take(8).toList()) == 'FUKAOT01'
        ? 'xor'
        : switch (patch[187]) {
            1 => 'shift',
            2 => 'full',
            3 => 'blocks',
            _ => throw StateError('Unknown AOT format'),
          };
    stdout.writeln('Signed AOT patch (${patch.length} bytes, $codec)');
    return;
  }
  if (args.length >= 4 && args.first == 'bind-service') {
    stdout.write(
      generateServiceBinding(
        await File(args[1]).readAsString(),
        args[2],
        args.skip(3).toSet(),
      ),
    );
    return;
  }
  if (args.length == 3 && args.first == "bind") {
    stdout.write(generateBinding(await File(args[1]).readAsString(), args[2]));
    return;
  }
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
  if ((args.length == 3 && args.first == 'verify') ||
      (args.length == 4 &&
          ['publish', 'verify', 'promote', 'gate'].contains(args.first))) {
    final manifest = File(args[1]).absolute;
    final key = SimplePublicKey(
      base64Decode(args[2]),
      type: KeyPairType.ed25519,
    );
    final release = await Release.verify(await manifest.readAsString(), key);
    final assets = [manifest.path];
    for (final artifact in [
      release.module,
      release.installer,
      release.aot,
    ].nonNulls) {
      final file = File(p.join(manifest.parent.path, artifact.name));
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await file.length() != artifact.size ||
          (await Artifact.fromFile(file)).digest != artifact.digest) {
        throw const FormatException('Cannot publish damaged asset');
      }
      assets.add(file.path);
      if (artifact.hasZstd) {
        final zstd = File('${file.path}.zst');
        await artifact.verifySidecar(zstd);
        assets.add(zstd.path);
      }
    }
    if (args.first == 'verify') {
      stdout.writeln(
        jsonEncode({
          'version': release.version,
          'files': assets.map(p.basename).toList(),
        }),
      );
      return;
    }
    if (args.first == 'gate' || args.first == 'promote') {
      final config = jsonDecode(
        await File(args[3]).readAsString(),
      ) as Map<String, dynamic>;
      final next = args.first == 'gate'
          ? release.withHealth(
              RolloutHealth(
                version: config['version'],
                samples: config['samples'],
                failures: config['failures'],
                minimumSamples: config['minimumSamples'],
                maxFailureBasisPoints: config['maxFailureBasisPoints'],
              ),
              nextSequence: config['sequence'],
              requestedRollout: config['rollout'],
            )
          : release.promote(
              toChannel: config['channel'],
              toVersion: config['version'],
              nextSequence: config['sequence'],
              rollout: config['rollout'] ?? 100,
            );
      final seed = await stdin.transform(utf8.decoder).join();
      final signer = await Ed25519().newKeyPairFromSeed(
        base64Decode(seed.trim()),
      );
      stdout.writeln(await next.sign(signer));
      return;
    }
    final repository = args[3];
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$')
        .hasMatch(repository)) {
      throw ArgumentError('Expected owner/repository');
    }
    final version = 'v${release.version}';
    final result = await Process.run('gh', [
      'release',
      'create',
      version,
      '--verify-tag',
      '--draft',
      '--repo',
      repository,
      '--title',
      version,
      '--notes',
      release.notes,
      ...assets,
    ]);
    if (result.exitCode != 0) {
      throw StateError('GitHub draft failed: ${result.stderr}');
    }
    stdout.write(result.stdout);
    return;
  }
  if (args.length == 5 && args.first == 'seal') {
    final seed = await stdin.transform(utf8.decoder).join();
    final key = await Ed25519().newKeyPairFromSeed(base64Decode(seed.trim()));
    stdout.writeln(
      await signBundle(Directory(args[1]), args[2], args[3], args[4], key),
    );
    return;
  }
  if (args.length != 2 ||
      !['sign', 'plan', 'pack', 'build'].contains(args.first)) {
    stderr.writeln(
      'update_kit publish out/update.json publicKey owner/repo\nupdate_kit verify update.json publicKey\nupdate_kit bind entry.dart ClassName\nupdate_kit gate|promote update.json publicKey config.json < private.key\nupdate_kit plan|pack|build config.json\nupdate_kit seal root app version entry < private.key\nupdate_kit keygen > private.key\nupdate_kit sign release.json < private.key > update.json',
    );
    exitCode = 64;
    return;
  }
  final config =
      jsonDecode(await File(args.last).readAsString()) as Map<String, dynamic>;
  Directory? output;
  if (args.first != 'sign') {
    final next = Directory(config['next']);
    final result = await plan(
      Directory(config['base']),
      next,
      entry: config['entry'],
      serviceFunctions: Set<String>.from(
        config['serviceFunctions'] ?? const [],
      ),
      restoreAssets: config['restoreAssets'] == true,
      assets: Set<String>.from(config['assets'] ?? const []),
    );
    final report = jsonEncode({
      'delivery': result.delivery.name,
      'changes': result.changes,
      'reason': result.reason,
    });
    if (args.first == 'plan') {
      stdout.writeln(report);
      return;
    }
    stderr.writeln(report);
    if (result.delivery == Delivery.unchanged) return;
    if (config['module'] != null || config['aot'] != null) {
      throw ArgumentError('pack selects the module or AOT payload');
    }
    output = Directory(config['out']);
    if (await output.exists()) {
      throw ArgumentError('Use a fresh output directory');
    }
    final file = await pack(result, next, output);
    if (file != null) {
      if (config['baseline'] == null) {
        throw ArgumentError('Expected bundled baseline version');
      }
      config['module'] = file.path;
    }
    if (config['installer'] case final String path) {
      config['installer'] = (await File(
        path,
      ).copy(p.join(output.path, p.basename(path)))).path;
      config['differential'] = true;
    }
  }
  Future<Artifact?> asset(String field) async {
    final path = config[field] as String?;
    return path == null
        ? null
        : await Artifact.fromFile(
            File(path),
            zstdPath: field == 'installer' ? config['zstdPath'] : null,
            fastCdc: config['fastCdc'] == true && field == 'installer',
            differential:
                config['differential'] == true && field == 'installer',
          );
  }

  final secrets = await stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  final build = config['aotBuild'] as Map<String, dynamic>?;
  if (secrets.length != (build == null ? 1 : 2) ||
      (build != null && output == null)) {
    throw ArgumentError(
      'Supply a manifest seed, plus a separate runner seed only for an AOT build',
    );
  }
  final key = await Ed25519().newKeyPairFromSeed(base64Decode(secrets.first));
  if (build != null) {
    final runnerKey = await Ed25519().newKeyPairFromSeed(
      base64Decode(secrets.last),
    );
    if ((await runnerKey.extractPublicKey()) ==
        (await key.extractPublicKey())) {
      throw ArgumentError('Use separate keys for the feed and runner');
    }
    if (config['module'] == null) {
      final installer = config['installer'] as String?;
      final nativeBytes = build['nativeBytes'] as int?;
      final size = installer == null ? null : await File(installer).length();
      final candidate = await planAot(
        target: config['target'],
        installed: Directory(build['installed']),
        updated: Directory(build['updated']),
        entry: build['entry'],
        app: config['app'],
        current: config['baseline'],
        version: config['version'],
        sequence: config['sequence'],
        signer: runnerKey,
        adaptive: build['adaptive'] == true,
        nativeBytes: size != null && (nativeBytes == null || nativeBytes > size)
            ? size
            : nativeBytes,
      );
      final bytes = candidate.patch;
      stderr.writeln(
        jsonEncode({
          'delivery': bytes == null ? 'native' : 'aot',
          'reason': candidate.reason,
          'patchBytes': bytes?.length,
        }),
      );
      if (bytes != null) {
        final file = await File(p.join(output!.path, 'code.aot'))
            .create(exclusive: true);
        await file.writeAsBytes(bytes, flush: true);
        config['aot'] = file.path;
      }
    }
  }
  final release = Release(
    app: config['app'],
    channel: config['channel'],
    target: config['target'],
    version: config['version'],
    rollout: config['rollout'] ?? 100,
    notes: config['notes'] ?? '',
    abi: config['abi'],
    mandatory: config['mandatory'] ?? false,
    sequence: config['sequence'] ?? 0,
    revoked: Set<String>.from(config['revoked'] ?? const []),
    mandatoryAfter: config['mandatoryAfter'] == null
        ? null
        : DateTime.parse(config['mandatoryAfter']),
    baseline: config['baseline'],
    module: await asset('module'),
    aot: await asset('aot'),
    installer: await asset('installer'),
    sparkle: config['sparkle'] ?? false,
  );
  final envelope = await release.sign(key);
  if (output == null) {
    stdout.writeln(envelope);
  } else {
    await File(p.join(output.path, 'update.json'))
        .writeAsString(envelope, flush: true);
  }
}
