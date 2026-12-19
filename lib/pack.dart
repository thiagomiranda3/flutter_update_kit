// Offline planner. Compare full, exported input trees to the bundled baseline.
// Unknown files, removals and mixed changes always require a native release.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_update_kit/logic.dart';
import 'package:path/path.dart' as p;

enum Delivery { unchanged, overlay, logic, native }

typedef Plan = ({Delivery delivery, List<String> changes});

Future<Map<String, String>> _scan(Directory directory) async {
  final files = <String, String>{};
  await for (final node in directory.list(
    recursive: true,
    followLinks: false,
  )) {
    if (node is Directory) continue;
    final name = p.split(p.relative(node.path, from: directory.path)).join('/');
    if (node is! File) {
      throw FormatException('Export regular inputs only: $name');
    }
    files[name] =
        '${(await node.stat()).mode & 73}:${await sha256.bind(node.openRead()).first}';
  }
  return files;
}

bool _asset(String name) =>
    name.startsWith('assets/') &&
    name
        .split('/')
        .every((s) => RegExp(r'^[a-zA-Z0-9_-][a-zA-Z0-9_.-]*$').hasMatch(s)) &&
    [
      '.json',
      '.png',
      '.jpg',
      '.webp',
      '.ttf',
      '.otf',
      '.txt',
    ].contains(p.posix.extension(name));

Future<Plan> plan(
  Directory base,
  Directory next, {
  String? entry,
  Set<String> assets = const {},
}) async {
  final a = await _scan(base);
  final b = await _scan(next);
  final changes = {
    ...a.keys,
    ...b.keys,
  }.where((name) => a[name] != b[name]).toList()..sort();
  if (changes.isEmpty) return (delivery: Delivery.unchanged, changes: changes);
  if (changes.every(
    (name) => assets.contains(name) && _asset(name) && b.containsKey(name),
  )) {
    return (delivery: Delivery.overlay, changes: changes);
  }
  if (changes.length == 1 &&
      changes.single == entry &&
      entry!.endsWith('.dart') &&
      b.containsKey(entry)) {
    return (delivery: Delivery.logic, changes: changes);
  }
  return (delivery: Delivery.native, changes: changes);
}

/// The caller supplies immutable source snapshots, never a developer's working
/// tree. A failed compilation aborts packaging before any manifest is signed.
Future<File?> pack(Plan result, Directory next, Directory output) async {
  await output.create(recursive: true);
  switch (result.delivery) {
    case Delivery.unchanged:
    case Delivery.native:
      return null;
    case Delivery.overlay:
      final data = <String, String>{};
      var total = 0;
      for (final name in result.changes) {
        final file = File(p.join(next.path, name));
        total += await file.length();
        if (total > 16 * 1024 * 1024) {
          throw const FormatException('Overlay too large');
        }
        data[name] = base64Encode(await file.readAsBytes());
      }
      return File(p.join(output.path, 'assets.overlay'))
          .writeAsString(jsonEncode(data));
    case Delivery.logic:
      final source = await File(p.join(next.path, result.changes.single))
          .readAsString();
      return File(p.join(output.path, 'main.evc')).writeAsBytes(
        compileLogic({
          'patch': {'main.dart': source},
        }),
      );
  }
}
