// Offline size experiment only. Rebuild changed files in temporary storage.
// No install, signing, execution, source edits or writing a distributable patch.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_update_kit/src/aot_delta.dart';
import 'package:path/path.dart' as p;

typedef _Entry = ({int mode, String? digest, int size});
const _limit = 128 * 1024 * 1024;

Future<Map<String, _Entry>> _scan(Directory root) async {
  if (await FileSystemEntity.type(root.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw const FormatException('Use a regular build directory');
  }
  final result = <String, _Entry>{};
  await for (final node in root.list(recursive: true, followLinks: false)) {
    if (node is! Directory && node is! File) {
      throw const FormatException('Use self-contained trees without links');
    }
    final path = p.relative(node.path, from: root.path);
    final stat = await node.stat();
    if (node is File &&
        (stat.size > _limit || stat.type != FileSystemEntityType.file)) {
      throw const FormatException('Use regular files up to 128 MiB');
    }
    result[path] = (
      mode: Platform.isWindows ? 0 : stat.mode & 511,
      size: node is File ? stat.size : 0,
      digest: node is File
          ? (await sha256.bind(node.openRead()).first).toString()
          : null,
    );
  }
  return result;
}

/// Compare exact contents without touching either input tree.
Future<Map<String, Object>> compareTrees(
  Directory before,
  Directory after,
) async {
  final watch = Stopwatch()..start();
  final base = await _scan(before), next = await _scan(after);
  final scratch = await Directory.systemTemp.createTemp('kit-binary-probe-');
  final changes = <List<Object?>>[];
  var added = 0,
      removed = 0,
      modeChanges = 0,
      changed = 0,
      reused = 0,
      body = 0,
      full = 0;
  try {
    final empty = await File(p.join(scratch.path, 'empty')).create();
    final rebuilt = File(p.join(scratch.path, 'rebuilt'));
    for (final path in ({...base.keys, ...next.keys}.toList()..sort())) {
      final old = base[path], target = next[path];
      if (target == null) {
        removed++;
        changes.add([path, 'remove', old?.digest]);
        continue;
      }
      if (old == null) added++;
      if (old != null && old.mode != target.mode) modeChanges++;
      if (old == target) {
        reused += target.size;
        continue;
      }
      if (target.digest == null || old?.digest == target.digest) {
        reused += target.size;
        changes.add([
          path,
          target.digest == null ? 'directory' : 'mode',
          target.mode,
          target.digest,
        ]);
        continue;
      }
      if (old != null) changed++;
      final source = old?.digest == null
          ? empty
          : File(p.join(before.path, path));
      final output = await File(p.join(after.path, path)).readAsBytes();
      final input = await source.readAsBytes();
      final delta = encodeAot(
        input,
        output,
        adaptive: true,
        extraHeaderBytes: 4,
        onSample: (codec, bytes) {
          if (codec == 'full') full += bytes;
        },
      );
      final original = await source.open();
      try {
        final dest = await rebuilt.open(mode: FileMode.write);
        try {
          writeRunnerImage(
            original,
            dest,
            delta.bytes,
            delta.kind,
            target.size,
            delta.offset,
          );
        } finally {
          await dest.close();
        }
      } finally {
        await original.close();
      }
      if ((await sha256.bind(rebuilt.openRead()).first).toString() !=
          target.digest) {
        throw StateError('Reconstructed bytes differ from target');
      }
      body += delta.bytes.length;
      changes.add([
        path,
        delta.kind,
        target.mode,
        old?.digest,
        target.digest,
        target.size,
        delta.offset,
        delta.bytes.length,
      ]);
    }
    final metadata = ZLibEncoder(
      raw: true,
      level: 9,
    ).convert(utf8.encode(jsonEncode(changes))).length;
    return {
      'added': added,
      'removed': removed,
      'changedFiles': changed,
      'modeChanges': modeChanges,
      'unchangedBytes': reused,
      'fullChangedFilesDeflateBytes': full,
      'deltaBodyBytes': body,
      'estimatedIndexBytes': metadata,
      'estimateBytes': body + metadata,
      'reconstructedFiles': changes.where((e) => e.length == 8).length,
      'elapsedMs': watch.elapsedMilliseconds,
      'processPeakRss': ProcessInfo.maxRss,
    };
  } finally {
    await scratch.delete(recursive: true);
  }
}

Future<void> main(List<String> args) async {
  if (args.length != 2) throw ArgumentError('compare_trees BEFORE AFTER');
  stdout.writeln(
    jsonEncode(await compareTrees(Directory(args[0]), Directory(args[1]))),
  );
}
