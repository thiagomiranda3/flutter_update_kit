// Offline macOS publisher. Keep the binary header in sync with AOTPatch.swift.
/// Offline signer for experimental macOS code-only patches.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/src/aot_delta.dart';
import 'package:flutter_update_kit/src/macos_build.dart';
import 'package:path/path.dart' as p;

const _app = 'Frameworks/App.framework/Versions/A/App';
const _engine = 'Frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS';
const _limit = 128 * 1024 * 1024;

/// The runner, plugins, framework resources and assets must be interchangeable.
/// Compare links themselves and never follow them while walking a bundle.
Map<String, String> _inventory(Directory root) {
  final entries = <String, String>{};
  for (final entity in root.listSync(recursive: true, followLinks: false)) {
    // The macOS bundle format uses POSIX names even on a Windows publisher.
    final relative = p.relative(entity.path, from: root.path);
    final name = p.posix.joinAll(p.split(relative));
    if (name == _app || name == '_CodeSignature/CodeResources') continue;
    entries[name] = switch (entity) {
      Link link => 'link:${link.targetSync()}',
      File file => sha256.convert(file.readAsBytesSync()).toString(),
      Directory() => 'directory',
      _ => throw FormatException('Unsupported file: $name'),
    };
  }
  return entries;
}

Uint8List _read(Directory root, String path) {
  final file = File(p.join(root.path, path));
  if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
          FileSystemEntityType.file ||
      file.lengthSync() <= 0 ||
      file.lengthSync() > _limit) {
    throw FormatException('Invalid AOT input: $path');
  }
  return file.readAsBytesSync();
}

/// Both inputs are trusted release builds from the same CI job. Always diff
/// against the originally distributed bundle, even for skipped patches.
/// Set [adaptive] only for hosts with the version 2 Swift decoder. The
/// default wire format remains compatible with earlier runners.
Future<Uint8List> buildMacAotPatch({
  required Directory installed,
  required Directory updated,
  required int sequence,
  required KeyPair signer,
  bool adaptive = false,
}) async {
  if (sequence <= 0) throw ArgumentError.value(sequence, 'sequence');
  final base = Directory(p.join(installed.path, 'Contents'));
  final next = Directory(p.join(updated.path, 'Contents'));
  final before = _inventory(base);
  final after = _inventory(next);
  var verified = false;
  for (final name in {...before.keys, ...after.keys}) {
    if (before[name] != after[name]) {
      final runner = p.posix.dirname(name) == 'MacOS';
      final leaf = p.posix.basename(name);
      final binary =
          runner ||
          (name != _engine &&
              name == 'Frameworks/$leaf.framework/Versions/A/$leaf');
      if (Platform.isMacOS &&
          binary &&
          before.containsKey(name) &&
          after.containsKey(name) &&
          before[name]!.length == 64 &&
          after[name]!.length == 64) {
        if (!verified) {
          for (final app in [installed, updated]) {
            final result = await Process.run('/usr/bin/codesign', [
              '--verify',
              '--strict',
              '--deep',
              app.absolute.path,
            ]);
            if (result.exitCode != 0) {
              throw const FormatException('Host signature verification failed');
            }
          }
          verified = true;
        }
        if (sameMacBuild(
          File(p.join(base.path, name)),
          File(p.join(next.path, name)),
          runner: runner,
        )) {
          continue;
        }
      }
      throw FormatException('Use a native update. Changed host file: $name');
    }
  }
  final runner = before.keys.singleWhere(
    (name) => p.posix.dirname(name) == 'MacOS' && name != 'MacOS/.DS_Store',
  );
  final original = _read(base, _app);
  final target = _read(next, _app);
  final targetHash = sha256.convert(target);
  final baseHash = sha256.convert(original);
  if (targetHash == baseHash) throw const FormatException('No AOT change');
  final delta = encodeAot(
    original,
    target,
    adaptive: adaptive,
    extraHeaderBytes: 8,
  );
  final compressed = delta.bytes;
  final extended = delta.kind != 'xor';
  final codec = ByteData(8)
    ..setUint32(0, switch (delta.kind) {
      'blocks' => 3,
      'full' => 2,
      _ => 1,
    })
    ..setUint32(4, delta.offset);
  if (compressed.length > _limit) throw const FormatException('Patch too big');
  final sizes = ByteData(16)
    ..setUint64(0, sequence)
    ..setUint64(8, target.length);
  final header = Uint8List.fromList([
    ...ascii.encode(extended ? 'FUKAOT02' : 'FUKAOT01'),
    ...sizes.buffer.asUint8List(),
    ...sha256.convert(_read(base, runner)).bytes,
    ...sha256.convert(_read(base, _engine)).bytes,
    ...baseHash.bytes,
    ...targetHash.bytes,
    ...sha256.convert(compressed).bytes,
    if (extended) ...codec.buffer.asUint8List(),
  ]);
  final signature = await Ed25519().sign(header, keyPair: signer);
  return (BytesBuilder(copy: false)
        ..add(header)
        ..add(signature.bytes)
        ..add(compressed))
      .takeBytes();
}
