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
import 'supervisor.dart';

const _limit = 128 * 1024 * 1024;
const _signature = 64;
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
  if (header.length > 4096) throw const FormatException('Oversized metadata');
  final seal = await Ed25519().sign(header, keyPair: signer);
  return (BytesBuilder(copy: false)
        ..add(seal.bytes)
        ..add(header)
        ..addByte(10)
        ..add(delta.bytes))
      .takeBytes();
}

class _Bounded implements Sink<List<int>> {
  final Uint8List bytes;
  int written = 0;
  _Bounded(int size) : bytes = Uint8List(size);
  @override
  void add(List<int> data) {
    if (written + data.length > bytes.length) {
      throw const FormatException('Oversized AOT output');
    }
    bytes.setRange(written, written + data.length, data);
    written += data.length;
  }

  @override
  void close() {
    if (written != bytes.length) {
      throw const FormatException('Truncated AOT output');
    }
  }
}

/// Rebuilds a fresh candidate in a private staging directory on the launcher's
/// filesystem. Supply the exact expected version from trusted release policy.
/// Both complete bundle signatures are verified. No code is launched here.
/// Supply [freeBytes] to check the staging volume against the full copy size
/// before decoding. [reserveBytes] leaves additional space on this volume
/// and requires [freeBytes] when nonzero. The copied AOT file may temporarily be larger than its replacement.
Future<BundleSlot> stageRunnerPatch({
  required BundleSupervisor supervisor,
  required BundleSlot base,
  required Directory staging,
  required String target,
  required String version,
  required Uint8List patch,
  Future<int> Function(Directory directory)? freeBytes,
  int reserveBytes = 0,
}) async {
  if (Platform.isIOS || Platform.isAndroid) {
    throw UnsupportedError('Desktop only');
  }
  final name = _location(target);
  if (patch.length <= _signature || patch.length > _limit + 4161) {
    throw const FormatException('Invalid patch size');
  }
  final end = patch.indexOf(10, _signature);
  if (end <= _signature || end > 4160) {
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
  final info = jsonDecode(utf8.decode(header)) as Map<String, dynamic>;

  final size = info['size'] as int;
  final offset = info['offset'] as int;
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
      !['xor', 'shift', 'full', 'blocks'].contains(info['codec']) ||
      (info['codec'] == 'blocks' && offset != 0) ||
      info['digest'] is! String) {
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
  if (freeBytes != null) {
    final available = await freeBytes(staging);
    var budget = available < reserveBytes ? 0 : available - reserveBytes;
    await for (final file in base.root.list(
      recursive: true,
      followLinks: false,
    )) {
      if (file is! File) continue;
      final length = await file.length();
      final isImage = p.relative(file.path, from: base.root.path) == name;
      budget -= isImage && size > length ? size : length;
      if (budget < 0) {
        throw const FileSystemException('Insufficient runner staging space');
      }
    }
  }
  final code = await _decodeRunner(
    TransferableTypedData.fromList([Uint8List.sublistView(patch, end + 1)]),
    info['digest'],
    base.root.absolute.path,
    name,
    info['codec'],
    size,
    offset,
  );
  final root = await staging.createTemp('trial-');
  try {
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
        final copy = await node.copy(destination);
        if (path == name) await copy.writeAsBytes(code, flush: true);
      } else {
        throw const FormatException('Unsupported link in base');
      }
    }
    final result = BundleSlot(root, version, info['signature'] as String);
    await supervisor.verifySlot(result);
    return result;
  } catch (_) {
    await root.delete(recursive: true);
    rethrow;
  }
}

// Keep callbacks, open handles and the supervisor out of the worker isolate.
// Isolate.run transfers its resulting byte buffer back when the worker exits.
Future<Uint8List> _decodeRunner(
  TransferableTypedData transfer,
  String digest,
  String basePath,
  String name,
  String codec,
  int size,
  int offset,
) => Isolate.run(() async {
  final payload = transfer.materialize().asUint8List();
  if (sha256.convert(payload).toString() != digest) {
    throw const FormatException('Mismatched or corrupt patch');
  }
  final old = await _code(Directory(basePath), name);
  final blocks = codec == 'blocks';
  final out = _Bounded(blocks ? blockStreamSize(size) : size);
  ZLibDecoder(raw: true).startChunkedConversion(out)
    ..add(payload)
    ..close();
  out.close();
  final code = blocks ? decodeAotBlocks(old, out.bytes, size) : out.bytes;
  if (!blocks && codec != 'full') {
    for (var i = 0; i < size; i++) {
      final j = i < offset ? i : i - (size - old.length);
      if (j >= 0 && j < old.length && (i < offset || j >= offset)) {
        out.bytes[i] ^= old[j];
      }
    }
  }
  return code;
});
