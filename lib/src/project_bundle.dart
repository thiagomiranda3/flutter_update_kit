// Offline checks for a trusted build pipeline. The machine headers establish
// the build target, not authenticity. See the PE and ELF references in MIGRATION.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'desktop_config.dart';
import 'github_releases.dart';

/// Identify the OS and architecture without launching the file.
Future<String> desktopImageTarget(File file) async {
  Never invalid() =>
      throw const FormatException('Unsupported desktop image header');
  final stream = await file.open();
  try {
    final head = await stream.read(64);
    if (head.length != 64) invalid();
    final data = ByteData.sublistView(head);
    if (data.getUint32(0) == 0x7f454c46 && head[4] == 2 && head[5] == 1) {
      return switch (data.getUint16(18, Endian.little)) {
        62 => 'linux-x64',
        183 => 'linux-arm64',
        _ => invalid(),
      };
    }
    if (data.getUint16(0) != 0x4d5a) invalid();
    final offset = data.getUint32(60, Endian.little);
    if (offset < 64 || offset > 1024 * 1024) invalid();
    await stream.setPosition(offset);
    final header = await stream.read(26);
    if (header.length != 26) invalid();
    final pe = ByteData.sublistView(header);
    if (pe.getUint32(0) != 0x50450000 ||
        pe.getUint16(24, Endian.little) != 0x20b) {
      invalid();
    }
    return switch (pe.getUint16(4, Endian.little)) {
      0x8664 => 'windows-x64',
      0xaa64 => 'windows-arm64',
      _ => invalid(),
    };
  } finally {
    await stream.close();
  }
}

/// Check the runner, engine and bundled settings against the selected
/// project before packaging without launching any application.
Future<void> checkDesktopBundle(
  DesktopConfig expected,
  Directory root,
  String entry,
) async {
  final windows = expected.target.startsWith('windows-');
  if (!releaseFilename.hasMatch(entry) ||
      windows != entry.toLowerCase().endsWith('.exe')) {
    throw const FormatException(
      'Expected a runner basename for this desktop target',
    );
  }
  Future<File> member(List<String> parts) async {
    var path = root.path;
    for (var i = 0; i < parts.length; i++) {
      path = p.join(path, parts[i]);
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type !=
          (i == parts.length - 1
              ? FileSystemEntityType.file
              : FileSystemEntityType.directory)) {
        throw const FormatException('Missing or linked desktop bundle member');
      }
    }
    return File(path);
  }

  final runner = await member([entry]);
  final engine = await member(
    windows ? ['flutter_windows.dll'] : ['lib', 'libflutter_linux_gtk.so'],
  );
  if (await desktopImageTarget(runner) != expected.target ||
      await desktopImageTarget(engine) != expected.target) {
    throw const FormatException(
      'Runner or engine differs from the desktop target',
    );
  }
  final asset = await member([
    'data',
    'flutter_assets',
    'assets',
    'update_kit.json',
  ]);
  final bytes = await asset
      .openRead(0, 8193)
      .fold<List<int>>([], (a, b) => a..addAll(b));
  if (bytes.length > 8192) {
    throw const FormatException('Oversized bundled settings');
  }
  final config = DesktopConfig.parse(
    utf8.decode(bytes),
    installedVersion: expected.version,
    app: expected.app,
    target: expected.target,
  );
  if (jsonEncode(config) != jsonEncode(expected)) {
    throw const FormatException(
      'Bundled release settings differ from the project',
    );
  }
}

/// Copy a checked release tree to an empty, private package workspace.
Future<void> stageDesktopBundle(
  DesktopConfig config,
  Directory bundle,
  String runner,
  Directory bin,
) async {
  final source = await bundle.resolveSymbolicLinks();
  final work = await bin.resolveSymbolicLinks();
  if (p.equals(source, work) || p.isWithin(source, work)) {
    throw const FormatException('Choose an output outside the Flutter bundle');
  }
  await checkDesktopBundle(config, bundle, runner);
  await for (final node in Directory(
    source,
  ).list(recursive: true, followLinks: false)) {
    final relative = p.relative(node.path, from: source);
    final target = p.join(bin.path, relative);
    final name = p.basename(relative).toLowerCase();
    if (name == '.env' ||
        name.endsWith('.key') ||
        name.endsWith('.p12') ||
        name.endsWith('.pfx') ||
        name == 'update_kit.yaml') {
      throw const FormatException(
        'Remove private project inputs from the bundle',
      );
    }
    if (node is Directory) {
      await Directory(target).create(recursive: true);
    } else if (node is File &&
        (await node.stat()).type == FileSystemEntityType.file) {
      await node.copy(target);
    } else {
      throw const FormatException(
        'Use a self-contained bundle without links or special files',
      );
    }
  }
  await checkDesktopBundle(config, bin, runner);
}

/// A trusted local packager gets explicit inputs, no signing material on
/// stdin and a bounded execution window. Do not relay tool output to CI.
Future<void> runPackager(
  String executable,
  List<String> args,
  Directory work,
  Map<String, String> environment,
) async {
  final process = await Process.start(
    executable,
    args,
    workingDirectory: work.path,
    includeParentEnvironment: false,
    environment: environment,
  );
  final drained = Future.wait([
    process.stdout.drain<void>(),
    process.stderr.drain<void>(),
  ]);
  drained.ignore();
  try {
    await process.stdin.close();
    final code = await process.exitCode.timeout(const Duration(minutes: 10));
    await drained.timeout(const Duration(seconds: 10));
    if (code != 0) {
      throw StateError('Desktop packager failed with exit code $code');
    }
  } on TimeoutException {
    process.kill(ProcessSignal.sigkill);
    await process.exitCode.timeout(const Duration(seconds: 10));
    rethrow;
  }
}
