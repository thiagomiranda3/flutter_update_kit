/// Code-only transfer for unpacked Windows and Linux Flutter releases.
/// Stage outside the running app, then use BundleSupervisor for trial and rollback.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

import 'src/aot_delta.dart';
import 'src/space.dart';
import 'supervisor.dart';

export 'src/space.dart' show UpdateSpaceException, UpdateSpacePhase;

const _limit = 128 * 1024 * 1024;
const _signature = 64;
const _metadataLimit = 4096;
const _headerLimit = _signature + _metadataLimit + 1;
const _prefix = 'flutter_update_kit/runner/1';

String _location(String target) => switch (target) {
  'windows' => p.join('data', 'app.so'),
  'linux' => p.join('lib', 'libapp.so'),
  _ => throw ArgumentError.value(target, 'target'),
};

Future<Map<String, String>> _files(Directory root) async {
  final result = <String, String>{};
  await for (final node in root.list(recursive: true, followLinks: false)) {
    final path = p.relative(node.path, from: root.path);
    if (node is Directory) {
      result[path] = 'dir';
    } else if (node is File) {
      final mode = Platform.isWindows ? 0 : (await node.stat()).mode & 511;
      result[path] = '$mode:${await sha256.bind(node.openRead()).first}';
    } else {
      throw const FormatException(
        'Only regular files and directories are supported',
      );
    }
  }
  return result;
}

Future<Uint8List> _code(Directory dir, String name) async {
  final file = File(p.join(dir.path, name));
  final length = await file.length();
  if (length == 0 || length > _limit) {
    throw const FormatException('Unsupported AOT image size');
  }
  return file.readAsBytes();
}

/// Produces a signed delta on the target OS. Only the standard App AOT
/// file may change. Native changes require the installer path.
Future<Uint8List> buildRunnerPatch({
  required Directory installed,
  required Directory updated,
  required String target,
  required String app,
  required String entry,
  required String current,
  required String version,
  required KeyPair signer,
  bool adaptive = false,
}) async {
  if (Version.parse(version) <= Version.parse(current)) {
    throw ArgumentError('Expected a newer version');
  }
  final name = _location(target);
  final before = await _files(installed), after = await _files(updated);
  if (!before.containsKey(entry) ||
      before[entry] == 'dir' ||
      entry == name ||
      before[name] == null ||
      after[name] == null ||
      before[name] == 'dir' ||
      after[name] == 'dir' ||
      before[name] == after[name]) {
    throw const FormatException('Missing runner or unchanged code');
  }
  if (before[name]!.split(':').first != after[name]!.split(':').first) {
    throw const FormatException('AOT permission changes need a native release');
  }
  for (final item in {...before.keys, ...after.keys}) {
    if (item != name && before[item] != after[item]) {
      throw FormatException('Use a native release for $item');
    }
  }
  final original = await _code(installed, name),
      next = await _code(updated, name);
  final delta = encodeAot(original, next, adaptive: true, blocks: adaptive);
  if (delta.bytes.length > _limit) {
    throw const FormatException('Oversized patch');
  }
  final header = utf8.encode(
    jsonEncode({
      'format': _prefix,
      'app': app,
      'target': target,
      'entry': entry,
      'current': current,
      'version': version,
      'base': await signBundle(installed, app, current, entry, signer),
      'signature': await signBundle(updated, app, version, entry, signer),
      'codec': delta.kind,
      'offset': delta.offset,
      'size': next.length,
      'digest': sha256.convert(delta.bytes).toString(),
    }),
  );
  if (header.length > _metadataLimit) {
    throw const FormatException('Oversized metadata');
  }
  final seal = await Ed25519().sign(header, keyPair: signer);
  return (BytesBuilder(copy: false)
        ..add(seal.bytes)
        ..add(header)
        ..addByte(10)
        ..add(delta.bytes))
      .takeBytes();
}

/// Rebuilds a candidate in a private staging directory on the launcher's
/// filesystem. Supply the exact expected version from trusted release policy.
/// Both complete bundle signatures are verified. No code is launched here.
/// Supply [freeBytes] to check the staging volume against the full copy size
/// before decoding. [reserveBytes] leaves additional space on this volume
/// and requires [freeBytes] when nonzero. The original code stays in the base slot.
/// With [reuseStaged], a retry under the same private staging parent can
/// reuse a complete immutable candidate for this signed patch. This verifies
/// the patch payload, both trees and native trust again. Damaged or linked
/// destinations fail closed. Serialize staging under one launcher owner.
Future<BundleSlot> stageRunnerPatch({
  required BundleSupervisor supervisor,
  required BundleSlot base,
  required Directory staging,
  required String target,
  required String version,
  required Uint8List patch,
  Future<int> Function(Directory directory)? freeBytes,
  int reserveBytes = 0,
  bool reuseStaged = false,
}) async {
  if (Platform.isIOS || Platform.isAndroid) {
    throw UnsupportedError('Desktop only');
  }
  final name = _location(target);
  if (patch.length <= _signature || patch.length > _limit + _headerLimit) {
    throw const FormatException('Invalid patch size');
  }
  final end = Uint8List.sublistView(
    patch,
    0,
    patch.length.clamp(0, _headerLimit),
  ).indexOf(10, _signature);
  if (end <= _signature ||
      end + 1 == patch.length ||
      patch.length - end - 1 > _limit) {
    throw const FormatException('Invalid header');
  }
  final header = patch.sublist(_signature, end);
  if (!await Ed25519().verify(
    header,
    signature: Signature(
      patch.sublist(0, _signature),
      publicKey: supervisor.key,
    ),
  )) {
    throw const FormatException('Invalid publisher signature');
  }
  final Map<String, dynamic> info;
  final int size, offset;
  final String signature, digest, codec;
  try {
    final decoded = jsonDecode(utf8.decode(header));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException();
    }
    info = decoded;
    if (info
        case {
          'size': int length,
          'offset': int start,
          'digest': String hash,
          'signature': String seal,
          'codec': String method,
        }
        when seal.length == 88 &&
            base64Decode(seal).length == 64 &&
            RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      size = length;
      offset = start;
      digest = hash;
      signature = seal;
      codec = method;
    } else {
      throw const FormatException();
    }
  } on FormatException {
    throw const FormatException('Invalid runner metadata');
  }
  if (info['format'] != _prefix ||
      info['target'] != target ||
      info['entry'] != supervisor.entry ||
      info['app'] != supervisor.app ||
      info['base'] != base.signature ||
      info['current'] != base.version ||
      info['version'] != version ||
      Version.parse(version) <= Version.parse(base.version) ||
      size <= 0 ||
      size > _limit ||
      offset < 0 ||
      offset > size ||
      !['xor', 'shift', 'full', 'blocks'].contains(codec) ||
      ((codec == 'blocks' || codec == 'full') && offset != 0) ||
      (codec == 'xor' && offset != size)) {
    throw const FormatException('Mismatched or corrupt patch');
  }
  final source = await base.root.resolveSymbolicLinks();
  final parent = await staging.resolveSymbolicLinks();
  if (p.equals(source, parent) || p.isWithin(source, parent)) {
    throw ArgumentError('Stage outside the application bundle');
  }
  await supervisor.verifySlot(base);
  if (reserveBytes < 0 || (reserveBytes > 0 && freeBytes == null)) {
    throw ArgumentError('Invalid runner space reserve or missing probe');
  }
  // The bounded signed header binds app, platform, both versions, seals and
  // payload digest. A version alone cannot identify a reusable installation.
  final reusable = reuseStaged
      ? Directory(p.join(parent, 'runner-${sha256.convert(header)}'))
      : null;
  if (reusable != null) {
    final kind = await FileSystemEntity.type(reusable.path, followLinks: false);
    if (kind != FileSystemEntityType.notFound) {
      if (kind != FileSystemEntityType.directory ||
          !p.equals(reusable.path, await reusable.resolveSymbolicLinks()) ||
          p.equals(source, reusable.path) ||
          p.isWithin(reusable.path, source)) {
        throw const FormatException('Invalid reusable runner directory');
      }
      if (freeBytes != null) {
        requireUpdateSpace(
          UpdateSpacePhase.runnerStaging,
          requiredBytes: 0,
          availableBytes: await freeBytes(staging),
          reserveBytes: reserveBytes,
        );
      }
      await _verifyPayload(
        TransferableTypedData.fromList([Uint8List.sublistView(patch, end + 1)]),
        digest,
      );
      final candidate = BundleSlot(reusable, version, signature);
      await supervisor.verifySlot(candidate);
      if (!p.equals(reusable.path, await reusable.resolveSymbolicLinks())) {
        throw const FormatException('Reusable runner directory changed');
      }
      return candidate;
    }
  }
  if (freeBytes != null) {
    final available = await freeBytes(staging);
    var requiredBytes = 0;
    await for (final file in base.root.list(
      recursive: true,
      followLinks: false,
    )) {
      if (file is! File) continue;
      final isImage = p.relative(file.path, from: base.root.path) == name;
      requiredBytes += isImage ? size : await file.length();
      if (requiredBytes < 0) {
        throw const FileSystemException('Runner tree exceeds supported size');
      }
    }
    requireUpdateSpace(
      UpdateSpacePhase.runnerStaging,
      requiredBytes: requiredBytes,
      availableBytes: available,
      reserveBytes: reserveBytes,
    );
  }
  final root = await staging.createTemp('trial-');
  final Directory published;
  try {
    final image = File(p.join(root.path, name));
    await image.parent.create(recursive: true);
    // Reconstruct a new regular file. Copying the old image first would
    // temporarily need its full length and could inherit a read-only mode.
    await image.create(exclusive: true);
    await _decodeRunner(
      TransferableTypedData.fromList([Uint8List.sublistView(patch, end + 1)]),
      digest,
      base.root.absolute.path,
      name,
      image.absolute.path,
      codec,
      size,
      offset,
    );
    if (!Platform.isWindows) {
      final original = await File(p.join(base.root.path, name)).stat();
      final mode = original.mode & 511;
      if (((await image.stat()).mode & 511) != mode) {
        final change = await Process.run('/bin/chmod', [
          mode.toRadixString(8),
          image.absolute.path,
        ]);
        if (change.exitCode != 0) {
          throw const FileSystemException('Cannot preserve runner code mode');
        }
      }
    }
    await for (final node in base.root.list(
      recursive: true,
      followLinks: false,
    )) {
      final path = p.relative(node.path, from: base.root.path);
      final destination = p.join(root.path, path);
      if (node is Directory) {
        await Directory(destination).create(recursive: true);
      } else if (node is File) {
        await File(destination).parent.create(recursive: true);
        if (path != name) await node.copy(destination);
      } else {
        throw const FormatException('Unsupported link in base');
      }
    }
    final result = BundleSlot(root, version, signature);
    await supervisor.verifySlot(result);
    if (reusable == null) return result;
    // Never expose a partially decoded tree at the reusable path.
    published = await root.rename(reusable.path);
  } catch (_) {
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Preserve the original error if a locked scratch tree survives.
    }
    rethrow;
  }
  final candidate = BundleSlot(published, version, signature);
  // Native trust policies can depend on the final executable path.
  if (supervisor.platformCheck != null) {
    await supervisor.verifySlot(candidate);
  }
  return candidate;
}

Future<void> _verifyPayload(TransferableTypedData transfer, String digest) =>
    Isolate.run(
      () => _checkDigest(transfer.materialize().asUint8List(), digest),
    );

void _checkDigest(Uint8List payload, String digest) {
  if (sha256.convert(payload).toString() != digest) {
    throw const FormatException('Mismatched or corrupt patch');
  }
}

// Keep callbacks, open handles and the supervisor out of the worker isolate.
// Write directly into the private candidate. Never modify the base slot.
Future<void> _decodeRunner(
  TransferableTypedData transfer,
  String digest,
  String basePath,
  String name,
  String destination,
  String codec,
  int size,
  int offset,
) => Isolate.run(() async {
  final payload = transfer.materialize().asUint8List();
  _checkDigest(payload, digest);
  final input = File(p.join(basePath, name)).openSync();
  try {
    if (input.lengthSync() <= 0 || input.lengthSync() > _limit) {
      throw const FormatException('Unsupported AOT image size');
    }
    final output = File(destination).openSync(mode: FileMode.write);
    try {
      writeRunnerImage(input, output, payload, codec, size, offset);
    } finally {
      output.closeSync();
    }
  } finally {
    input.closeSync();
  }
});
