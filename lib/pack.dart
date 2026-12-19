// Offline planner. Compare full, exported input trees to the bundled baseline.
// Unknown files, removals and mixed changes always require a native release.
/// Publisher tools for classifying baseline changes and preparing artifacts.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_update_kit/logic.dart';
import 'package:path/path.dart' as p;

/// Packaging decision for the full change set.
enum Delivery {
  /// No files changed.
  unchanged,

  /// Only approved resources changed.
  overlay,

  /// A compatible logic module can be compiled.
  logic,

  /// Build a complete application release.
  native,
}

/// Result of comparing exported source trees against the bundled baseline.
class Plan {
  /// Chosen delivery method.
  final Delivery delivery;

  /// Relative paths that differ from the baseline.
  final List<String> changes;

  /// Explanation of the decision for release review.
  final String reason;
  final Uint8List? _compiled;
  const Plan._(this.delivery, this.changes, this.reason, [this._compiled]);
}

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
      '.arb',
      '.png',
      '.jpg',
      '.webp',
      '.ttf',
      '.otf',
      '.txt',
    ].contains(p.posix.extension(name));

/// Allow only self-contained trees of simple relative imports. Keep the
/// module directory separate from sources shared with the native app.
Future<({Map<String, String> files, Set<String> inputs, String api})> _module(
  Directory dir,
  String entry,
  Map<String, String> inventory,
) async {
  final prefix = p.posix.dirname(entry);
  final files = <String, String>{};
  final inputs = <String>{};
  String? api;
  Future<void> visit(String name) async {
    if (!inputs.add(name)) return;
    if (!inventory.containsKey(name)) {
      throw const FormatException('Missing import');
    }
    final relative = p.posix.relative(name, from: prefix);
    final logical = name == entry ? 'main.dart' : relative;
    if (files.containsKey(logical)) {
      throw const FormatException('Module name collision');
    }
    final source = await File(p.join(dir.path, name)).readAsString();
    final unit = parseString(content: source).unit;
    files[logical] = source;
    if (name == entry) {
      final main = unit.declarations
          .whereType<FunctionDeclaration>()
          .singleWhere((d) => d.name.lexeme == 'main');
      final params = main.functionExpression.parameters!;
      api = '${main.returnType?.toSource()}${params.toSource()}';
    }
    for (final directive in unit.directives) {
      if (directive is! ImportDirective ||
          directive.configurations.isNotEmpty ||
          directive.deferredKeyword != null) {
        throw const FormatException('Unsupported directive');
      }
      final uri = directive.uri.stringValue;
      if (uri == 'dart:core' || uri == 'dart:math' || uri == 'dart:convert') {
        continue;
      }
      if (uri == null ||
          !RegExp(r'^[a-zA-Z0-9_/]+\.dart$').hasMatch(uri) ||
          p.posix.isAbsolute(uri)) {
        throw const FormatException('External dependency');
      }
      await visit(p.posix.normalize(p.posix.join(p.posix.dirname(name), uri)));
    }
  }

  await visit(entry);
  return (files: files, inputs: inputs, api: api!);
}

/// Classifies all changes together and selects native delivery on incompatibility.
Future<Plan> plan(
  Directory base,
  Directory next, {
  String? entry,
  bool restoreAssets = false,
  Set<String> assets = const {},
}) async {
  final a = await _scan(base);
  final b = await _scan(next);
  final changes = {
    ...a.keys,
    ...b.keys,
  }.where((name) => a[name] != b[name]).toList()..sort();
  if (changes.isEmpty) {
    if (restoreAssets && assets.isNotEmpty) {
      return Plan._(Delivery.overlay, changes, 'Restore bundled assets');
    }
    return Plan._(Delivery.unchanged, changes, 'Identical inputs');
  }
  if (changes.every(
    (name) => assets.contains(name) && _asset(name) && b.containsKey(name),
  )) {
    return Plan._(Delivery.overlay, changes, 'Allowlisted assets');
  }
  if (entry != null &&
      entry.endsWith('.dart') &&
      b.containsKey(entry) &&
      changes.every(b.containsKey)) {
    try {
      final module = await _module(next, entry, b);
      if (!changes.every(module.inputs.contains)) {
        return Plan._(Delivery.native, changes, 'Change outside module');
      }
      if (a.containsKey(entry) &&
          (await _module(base, entry, a)).api != module.api) {
        return Plan._(Delivery.native, changes, 'Entrypoint contract changed');
      }
      final bytes = compileLogic({'patch': module.files});
      return Plan._(Delivery.logic, changes, 'Compatible module', bytes);
    } on Object {
      return Plan._(
        Delivery.native,
        changes,
        'Unsupported import, syntax or bytecode',
      );
    }
  }
  return Plan._(Delivery.native, changes, 'Native, mixed or deleted inputs');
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
      return File(p.join(output.path, 'main.evc'))
          .writeAsBytes(result._compiled!);
  }
}

/// Generate an adapter around an explicitly registered, synchronous Dart
/// entry point. Service objects and method tear-offs reside in the host.
String generateBinding(String source, String name) {
  if (!RegExp(r'^[A-Z][A-Za-z0-9_]*$').hasMatch(name)) {
    throw const FormatException('Expected a Dart class name');
  }
  const supported = {'int', 'String', 'bool', 'double'};
  final unit = parseString(content: source).unit;
  final entry = unit.declarations.whereType<FunctionDeclaration>().singleWhere(
    (d) => d.name.lexeme == 'main',
  );
  final result = entry.returnType?.toSource();
  if (!supported.contains(result) ||
      entry.functionExpression.typeParameters != null) {
    throw const FormatException('Use a concrete primitive return type');
  }
  final params = entry.functionExpression.parameters!.parameters;
  final types = <String>[],
      arguments = <String>[],
      values = <String>[],
      fields = <String>[];
  for (final param in params) {
    final type = param.type?.toSource();
    final key = param.name?.lexeme;
    if (!param.isRequiredPositional ||
        param.functionTypedSuffix != null ||
        !supported.contains(type) ||
        key == null ||
        !RegExp(r'^[a-zA-Z][a-zA-Z0-9_]*$').hasMatch(key)) {
      throw const FormatException(
        'Use required positional primitive parameters',
      );
    }
    final value = 'v${types.length}';
    types.add(type!);
    arguments.add('$type $value');
    values.add(value);
    fields.add("'$key': $value");
  }
  final args = values.join(', ');
  return """// Generated by flutter_update_kit. Keep the fallback in the AOT host.
import 'package:flutter_update_kit/logic.dart' as kit;

class $name {
  final kit.VerifiedLogic? module;
  final $result Function(${types.join(', ')}) fallback;
  const $name(this.module, this.fallback);

  Future<$result> call(${arguments.join(', ')}) async {
    final loaded = module;
    if (loaded == null) return fallback($args);
    return loaded.invoke<$result>({${fields.join(', ')}}, () => fallback($args));
  }
}
""";
}
