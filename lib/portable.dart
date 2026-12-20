/// Relocatable, offline desktop updates for a trusted external launcher.
library;

import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

import 'preflight.dart';
import 'supervisor.dart';

/// A launcher-owned installation root. Provision the initial sealed tree under
/// versions/VERSION and a private data/original directory. Never accept launcher
/// settings or public keys from an incoming bundle.
final class PortableInstallation {
  final Directory _root;
  final BundleSupervisor _supervisor;
  final BundleSlot _initial;
  final Future<int> Function(Directory) _free;
  final int _reserve;
  static final _owners = <String>{};

  /// Bind only trusted local launch settings. Supply a native trust check for
  /// the installed executable, including Authenticode verification on Windows.
  factory PortableInstallation({
    required Directory root,
    required String app,
    required String entry,
    required SimplePublicKey key,
    required String version,
    required String signature,
    required Future<bool> Function(BundleSlot) platformCheck,
    Future<int> Function(Directory) freeBytes = availableBytes,
    int reserveBytes = 0,
  }) {
    if (reserveBytes < 0 ||
        !RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{0,160}$').hasMatch(entry)) {
      throw const FormatException(
        'Expected a portable runner basename and a valid reserve',
      );
    }
    final home = root.absolute;
    final supervisor = BundleSupervisor(
      app: app,
      entry: entry,
      key: key,
      journal: File(p.join(home.path, 'journal.json')),
      profiles: MigrationProfiles(
        Directory(p.join(home.path, 'data')),
        freeBytes: freeBytes,
        reserveBytes: reserveBytes,
      ),
      platformCheck: platformCheck,
    );
    return PortableInstallation._(
      home,
      supervisor,
      _slot(home, version, signature),
      freeBytes,
      reserveBytes,
    );
  }

  PortableInstallation._(
    this._root,
    this._supervisor,
    this._initial,
    this._free,
    this._reserve,
  );

  static BundleSlot _slot(Directory home, String version, String signature) {
    if (!RegExp(r'^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}$').hasMatch(version) ||
        Version.parse(version).toString() != version ||
        signature.length != 88 ||
        base64Decode(signature).length != 64 ||
        base64Encode(base64Decode(signature)) != signature) {
      throw const FormatException('Invalid portable version or signature');
    }
    return BundleSlot(
      Directory(p.join(home.path, 'versions', version)),
      version,
      signature,
    );
  }

  File get _selection => File(p.join(_root.path, 'slots.json'));

  // Serialize pair selection with staging and hold the outer lock for the
  // entire child lifetime. Always take the supervisor lock second.
  Future<T> _owned<T>(
    Future<T> Function(BundleSlot, BundleSlot?) action, {
    bool launching = false,
  }) async {
    final path = await _root.resolveSymbolicLinks();
    if (!_owners.add(path)) {
      throw const RecoveryRequired('Portable installation is busy');
    }
    try {
      for (final name in ['versions', 'data']) {
        if (await FileSystemEntity.type(
              p.join(path, name),
              followLinks: false,
            ) !=
            FileSystemEntityType.directory) {
          throw const RecoveryRequired('Missing or linked portable directory');
        }
      }
      final lock = File(p.join(path, 'portable.lock'));
      await _regularOrAbsent(lock);
      final handle = await lock.open(mode: FileMode.append);
      try {
        await handle.lock(FileLock.exclusive);
        var base = _initial;
        BundleSlot? next;
        if (await _regularOrAbsent(_selection)) {
          final raw = await _selection
              .openRead(0, 1025)
              .fold<List<int>>([], (a, b) => a..addAll(b));
          if (raw.length > 1024) {
            throw const FormatException('Oversized portable selection');
          }
          final info = jsonDecode(utf8.decode(raw));
          if (info case [[String v1, String s1], [String v2, String s2]]) {
            base = _slot(_root, v1, s1);
            next = _slot(_root, v2, s2);
            if (Version.parse(v1) < Version.parse(_initial.version) ||
                Version.parse(v2) <= Version.parse(v1)) {
              throw const RecoveryRequired('Invalid portable release order');
            }
          } else {
            throw const FormatException('Invalid portable selection');
          }
        }
        for (final slot in [base, ?next]) {
          final kind = await FileSystemEntity.type(
            slot.root.path,
            followLinks: false,
          );
          if (kind != FileSystemEntityType.directory &&
              kind != FileSystemEntityType.notFound) {
            throw const RecoveryRequired('Invalid portable slot');
          }
        }
        // A fresh installation and a first staged pair can both lack a
        // journal. Once a snapshot exists we cannot infer which profile
        // contains the latest edits, even if slots.json is missing too.
        if (!await _regularOrAbsent(_supervisor.journal)) {
          if (base.signature != _initial.signature ||
              base.version != _initial.version ||
              await _supervisor.profiles!.root
                  .list(followLinks: false)
                  .any((node) => p.basename(node.path).startsWith('trial-'))) {
            throw const RecoveryRequired('Missing portable activation journal');
          }
          if (launching && next != null) await _initializeJournal();
        }
        return await action(base, next);
      } finally {
        await handle.close();
      }
    } finally {
      _owners.remove(path);
    }
  }

  // Persist the initial selection under the portable lock before the
  // supervisor starts copying. An interruption during that first snapshot
  // can then retry without mistaking its scratch directory for lost state.
  Future<void> _initializeJournal() async {
    final journal = _supervisor.journal;
    final temp = File('${journal.path}.next');
    if (await _regularOrAbsent(temp)) await temp.delete();
    await temp.create(exclusive: true);
    await temp.writeAsString(
      jsonEncode({'active': _initial.signature}),
      flush: true,
    );
    await temp.rename(journal.path);
  }

  static Future<bool> _regularOrAbsent(File file) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return false;
    if (type != FileSystemEntityType.file) {
      throw const RecoveryRequired('Invalid portable state');
    }
    return true;
  }

  /// Start the last selected pair or the original application. The child
  /// receives a private UPDATE_PROFILE path and must call reportHealthy.
  Future<LaunchResult> run() => _owned(
    (base, next) => next == null
        ? _supervisor.runInitial(base)
        : _supervisor.run(base, next),
    launching: true,
  );

  /// With the app stopped, copy an approved, already extracted bundle from
  /// untrusted media. Verify the private copy before committing the pair.
  /// This never launches the update or deletes previously installed data.
  Future<void> stage(
    Directory source,
    String version,
    String signature,
  ) => _owned((base, next) async {
    var current = base;
    if (next != null) {
      final report = await _supervisor.inspectInstallations(base, next);
      if (report.interruptedTrial != false ||
          !const {
            JournalSelection.base,
            JournalSelection.candidate,
          }.contains(report.selected) ||
          (report.selected == JournalSelection.base &&
              report.candidateRejected != true)) {
        throw const RecoveryRequired(
          'Resolve the current upgrade before staging',
        );
      }
      if (report.selected == JournalSelection.candidate) current = next;
    } else if (await _regularOrAbsent(_supervisor.journal)) {
      throw const RecoveryRequired('Missing portable slot selection');
    }
    final candidate = _slot(_root, version, signature);
    if (Version.parse(version) <= Version.parse((next ?? base).version)) {
      throw const FormatException('Expected a newer portable version');
    }
    await _supervisor.verifySlot(current);
    final sourcePath = await source.resolveSymbolicLinks();
    final home = await _root.resolveSymbolicLinks();
    if (p.equals(home, sourcePath) ||
        p.isWithin(sourcePath, home) ||
        p.isWithin(home, sourcePath)) {
      throw const FormatException('Extract outside the portable installation');
    }
    final space = await _supervisor.previewProfileCopy();
    if (!space.fits) throw const RecoveryRequired('Insufficient profile space');
    var remaining = await _free(_root) - _reserve - space.requiredBytes;
    final temp = await _root.createTemp('.staging-');
    try {
      final tree = await Directory(p.join(temp.path, 'tree')).create();
      await for (final item in Directory(
        sourcePath,
      ).list(recursive: true, followLinks: false)) {
        final path = p.join(tree.path, p.relative(item.path, from: sourcePath));
        if (item is Directory) {
          await Directory(path).create();
        } else if (item is File &&
            (await item.stat()).type == FileSystemEntityType.file) {
          final size = await item.length();
          if (size > remaining) {
            throw const RecoveryRequired(
              'Insufficient space for the portable update',
            );
          }
          remaining -= size;
          final copy = await item.copy(path);
          if (await copy.length() != size) {
            throw const FormatException(
              'Portable source changed while copying',
            );
          }
        } else {
          throw const FormatException(
            'Portable releases require regular files and directories',
          );
        }
      }
      await _supervisor.verifySlot(BundleSlot(tree, version, signature));
      final existing = await FileSystemEntity.type(
        candidate.root.path,
        followLinks: false,
      );
      if (existing == FileSystemEntityType.notFound) {
        await tree.rename(candidate.root.path);
      } else if (existing != FileSystemEntityType.directory) {
        throw const RecoveryRequired('Invalid portable destination');
      }
      // A previous interruption can leave a complete, unselected directory.
      await _supervisor.verifySlot(candidate);
      if (!(await _supervisor.previewProfileCopy()).fits) {
        throw const RecoveryRequired(
          'Insufficient space for the portable profile',
        );
      }
      final pointer = File(p.join(temp.path, 'slots.json'));
      await pointer.writeAsString(
        jsonEncode([
          [current.version, current.signature],
          [version, signature],
        ]),
        flush: true,
      );
      await pointer.rename(_selection.path);
    } finally {
      try {
        await temp.delete(recursive: true);
      } on FileSystemException {
        // The medium may be gone. The old selection remains authoritative
        // until the final rename has succeeded.
      }
    }
  });
}
