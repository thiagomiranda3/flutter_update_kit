// Run from an external launcher. The two immutable installs and the journal
// belong to the launcher, outside both apps. No executable path from a feed.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

Future<void> reportHealthy() async {
  final ticket = Platform.environment['UPDATE_TRIAL'];
  if (ticket == null) return;
  stdout.writeln('UPDATE_READY $ticket');
  await stdout.flush();
}

class BundleSlot {
  final Directory root;
  final String version;
  final String signature;
  const BundleSlot(this.root, this.version, this.signature);
}

Future<List<int>> _inventory(
  Directory root,
  String app,
  String version,
  String entry,
) async {
  final base = await root.resolveSymbolicLinks();
  final nodes = <String, Object>{};
  await for (final node in Directory(
    base,
  ).list(recursive: true, followLinks: false)) {
    final name = p.relative(node.path, from: base);
    if (node is Link) {
      final target = await node.target();
      if (p.isAbsolute(target) ||
          !p.isWithin(base, await node.resolveSymbolicLinks())) {
        throw FormatException('Link outside bundle: $name');
      }
      nodes[name] = ['link', target];
    } else if (node is File) {
      final stat = await node.stat();
      nodes[name] = [
        'file',
        Platform.isWindows ? 0 : stat.mode & 511,
        (await sha256.bind(node.openRead()).first).toString(),
      ];
    } else if (node is Directory) {
      nodes[name] = ['directory'];
    } else {
      throw FormatException('Unsupported file: $name');
    }
  }
  if (!nodes.containsKey(entry) ||
      await FileSystemEntity.type(p.join(base, entry), followLinks: false) !=
          FileSystemEntityType.file) {
    throw const FormatException('Missing entry point');
  }
  final names = nodes.keys.toList()..sort();
  return utf8.encode(
    jsonEncode([
      'flutter_update_kit/bundle/1',
      app,
      version,
      entry,
      for (final name in names) [name, nodes[name]],
    ]),
  );
}

/// Offline publisher only. Ship the detached signature outside the sealed tree.
Future<String> signBundle(
  Directory root,
  String app,
  String version,
  String entry,
  KeyPair key,
) async {
  final inventory = await _inventory(root, app, version, entry);
  return base64Encode((await Ed25519().sign(inventory, keyPair: key)).bytes);
}

typedef LaunchResult = ({String version, bool rolledBack, int exitCode});

class BundleSupervisor {
  final String app, entry;
  final File journal;
  final SimplePublicKey key;
  final Duration timeout;
  BundleSupervisor({
    required this.app,
    required this.entry,
    required this.journal,
    required this.key,
    this.timeout = const Duration(seconds: 45),
  });

  Future<void> _verify(BundleSlot slot) async {
    final inventory = await _inventory(slot.root, app, slot.version, entry);
    if (!await Ed25519().verify(
      inventory,
      signature: Signature(base64Decode(slot.signature), publicKey: key),
    )) {
      throw const FormatException('Unauthenticated bundle');
    }
  }

  Future<void> _save(Map<String, dynamic> state) async {
    final tmp = await File('${journal.path}.next')
        .writeAsString(jsonEncode(state), flush: true);
    await tmp.rename(journal.path);
  }

  /// The caller supplies a previously trusted base and a candidate. Keep the
  /// launcher alive so stdout cannot break and concurrent launches are fenced.
  Future<LaunchResult> run(
    BundleSlot base,
    BundleSlot candidate, {
    Map<String, String> environment = const {},
  }) async {
    if (Version.parse(candidate.version) <= Version.parse(base.version)) {
      throw ArgumentError('Expected an upgrade');
    }
    await journal.parent.create(recursive: true);
    final lock = await File('${journal.path}.lock').open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.exclusive);
      await _verify(base);
      final state = await journal.exists()
          ? jsonDecode(await journal.readAsString()) as Map<String, dynamic>
          : <String, dynamic>{};
      final active = state['active'];
      if (active != null &&
          active != base.signature &&
          active != candidate.signature) {
        throw StateError('Missing last confirmed install');
      }
      if (state.remove('trial') case final String previous) {
        state['rejected'] = previous;
        await _save(state);
      }
      final approved = active == candidate.signature;
      if (state['rejected'] != candidate.signature || approved) {
        Process? child;
        try {
          await _verify(candidate);
          if (!approved) {
            state['active'] = base.signature;
            state['trial'] = candidate.signature;
            await _save(state);
          }
          child = await _start(candidate, environment);
        } on FormatException {
          // A corrupt candidate must never prevent the verified base boot.
        } on FileSystemException {
          // Missing or unreadable candidate.
        } on ProcessException {
          // OS refused to launch the candidate.
        }
        if (child != null) {
          state.remove('trial');
          state['active'] = candidate.signature;
          await _save(state);
          return (
            version: candidate.version,
            rolledBack: false,
            exitCode: await child.exitCode,
          );
        }
        state.remove('trial');
        state['active'] = base.signature;
        state['rejected'] = candidate.signature;
        await _save(state);
      }
      await _verify(base);
      final previous = await _start(base, environment);
      if (previous == null) throw StateError('Base failed startup');
      return (
        version: base.version,
        rolledBack: true,
        exitCode: await previous.exitCode,
      );
    } finally {
      await lock.close();
    }
  }

  Future<Process?> _start(
    BundleSlot slot,
    Map<String, String> environment,
  ) async {
    final random = Random.secure();
    final token = base64UrlEncode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    final child = await Process.start(
      p.join(slot.root.absolute.path, entry),
      const [],
      environment: {...environment, 'UPDATE_TRIAL': token},
    );
    final ready = Completer<bool>();
    void complete(bool value) {
      if (!ready.isCompleted) ready.complete(value);
    }

    unawaited(child.stderr.drain<void>());
    child.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (line == 'UPDATE_READY $token') complete(true);
          },
          onError: (Object error) => complete(false),
          onDone: () => complete(false),
        );
    if (await ready.future.timeout(timeout, onTimeout: () => false)) {
      return child;
    }
    child.kill(
      Platform.isWindows ? ProcessSignal.sigterm : ProcessSignal.sigkill,
    );
    await child.exitCode.timeout(const Duration(seconds: 10));
    return null;
  }
}
