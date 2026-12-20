// Publisher-only inventory. File selection comes exclusively from a verified
// release. Staging and feed promotion are separate local operations.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

import '../flutter_update_kit.dart';

Future<FileSystemEntityType> _type(FileSystemEntity item) =>
    FileSystemEntity.type(item.path, followLinks: false);

/// Signed metadata retained independently of subsequent changes to the source.
final class Publication {
  /// Original manifest file.
  final File manifest;

  /// Verified wire representation.
  final String envelope;

  /// Signed release description.
  final Release release;
  final SimplePublicKey _key;

  Publication._(this.manifest, this.envelope, this.release, this._key);

  /// Read only the policy so a damaged release can still be withdrawn.
  static Future<Publication> open(File file, SimplePublicKey key) =>
      _read(file, key);

  static Future<Publication> _read(
    File file,
    SimplePublicKey key, {
    SimplePublicKey? previousPublicKey,
  }) async {
    if (await _type(file) != FileSystemEntityType.file ||
        await file.length() > Release.maxManifestBytes) {
      throw const FormatException('Expected a bounded regular manifest file');
    }
    final bytes = await file
        .openRead(0, Release.maxManifestBytes + 1)
        .fold<List<int>>([], (all, part) => all..addAll(part));
    if (bytes.length > Release.maxManifestBytes) {
      throw const FormatException('Oversized manifest');
    }
    final text = utf8.decode(bytes);
    Future<Publication> verify(SimplePublicKey candidate) async =>
        Publication._(
          file.absolute,
          text,
          await Release.verify(text, candidate),
          candidate,
        );

    // A retry may already see the promoted feed. Verify the same bounded
    // snapshot with the operator's old key only if the current key fails.
    try {
      return await verify(key);
    } on FormatException {
      if (previousPublicKey == null) rethrow;
      return verify(previousPublicKey);
    }
  }

  Map<String, Artifact> get _members => {
    for (final item in [
      release.module,
      release.installer,
      release.aot,
    ].nonNulls) ...{
      item.name: item,
      if (item.hasZstd) '${item.name}.zst': item,
    },
  };

  Future<void> _check(File file, Artifact item) async {
    if (p.basename(file.path) != item.name) {
      await item.verifySidecar(file);
    } else if (await _type(file) != FileSystemEntityType.file ||
        await file.length() != item.size ||
        (await Artifact.fromFile(file)).digest != item.digest) {
      throw const FormatException('Cannot publish damaged asset');
    }
  }

  /// Include the signed files only. Sibling seeds and project inputs stay local.
  Future<List<String>> verifyFiles() async {
    final files = [manifest.path];
    for (final member in _members.entries) {
      final file = File(p.join(manifest.parent.path, member.key));
      await _check(file, member.value);
      files.add(file.path);
    }
    return files;
  }

  /// Copy into a caller-owned private workspace before the directory is
  /// committed. Revalidate each copy against the retained signed descriptors.
  Future<void> exportTo(Directory staging) async {
    await verifyFiles();
    for (final entry in _members.entries) {
      final copy = await File(p.join(manifest.parent.path, entry.key))
          .copy(p.join(staging.path, entry.key));
      await _check(copy, entry.value);
    }
    await File(p.join(staging.path, 'update.json'))
        .writeAsString(envelope, flush: true);
  }

  Future<void> _validateTransition(
    File feed,
    SimplePublicKey? previousPublicKey,
  ) async {
    if (await _type(feed) == FileSystemEntityType.notFound) {
      if (previousPublicKey != null) {
        throw const FormatException('Key rotation requires an existing feed');
      }
      return;
    }
    final old = await _read(feed, _key, previousPublicKey: previousPublicKey);
    _compare(old);
  }

  /// Apply the directory provider's transition rules to a remote snapshot.
  Future<void> validatePrevious(String text) async {
    _compare(
      Publication._(manifest, text, await Release.verify(text, _key), _key),
    );
  }

  void _compare(Publication old) {
    if (old.envelope == envelope) return;
    final previous = old.release;
    if (previous.app != release.app ||
        previous.channel != release.channel ||
        previous.target != release.target ||
        previous.sequence >= release.sequence ||
        Version.parse(previous.version) > Version.parse(release.version) ||
        !release.revoked.containsAll(previous.revoked)) {
      throw const FormatException(
        'Expected a newer policy on the same feed retaining withdrawals',
      );
    }
    // A missing deployed file may still be referenced by older clients.
    for (final entry in old._members.entries) {
      final next = _members[entry.key];
      if (next != null && next.digest != entry.value.digest) {
        throw const FormatException('Use distinct names for changed artifacts');
      }
    }
  }

  /// Write new assets without changing update.json. Promotion rechecks
  /// every destination file and atomically replaces the feed last.
  ///
  /// Supply [previousPublicKey] only during an explicit signing-key rotation.
  /// It authorizes verification of the existing destination feed for this
  /// call only. The new release must already be verified with the current key.
  Future<void> publishDirectory(
    Directory root, {
    required bool promote,
    bool preview = false,
    SimplePublicKey? previousPublicKey,
  }) async {
    if (previousPublicKey != null &&
        (previousPublicKey.type != KeyPairType.ed25519 ||
            previousPublicKey.bytes.length != 32)) {
      throw const FormatException('Expected an Ed25519 previous public key');
    }
    await verifyFiles();
    final type = await _type(root);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      throw const FormatException('Expected a regular publication directory');
    }
    if (previousPublicKey != null && type == FileSystemEntityType.notFound) {
      throw const FormatException('Key rotation requires an existing feed');
    }
    if (promote && type == FileSystemEntityType.notFound) {
      throw const FormatException('Stage the release before promotion');
    }
    final feed = File(p.join(root.path, 'update.json'));
    if (p.equals(feed.absolute.path, manifest.path)) {
      throw const FormatException('Keep the source outside the destination');
    }
    Future<void> apply(Directory? staging) async {
      await _validateTransition(feed, previousPublicKey);
      for (final entry in _members.entries) {
        final file = File(p.join(root.path, entry.key));
        if (promote || await _type(file) != FileSystemEntityType.notFound) {
          await _check(file, entry.value);
        } else if (staging != null) {
          final copy = await File(p.join(manifest.parent.path, entry.key))
              .copy(p.join(staging.path, entry.key));
          await _check(copy, entry.value);
          await copy.rename(file.path);
        }
      }
      if (promote && staging != null) {
        final pending = await File(p.join(staging.path, 'update.json'))
            .writeAsString(envelope, flush: true);
        await pending.rename(feed.path);
      }
    }

    if (preview) return apply(null);
    await root.create(recursive: true);
    final lock = File(p.join(root.path, '.update-kit.lock'));
    if (!const {
      FileSystemEntityType.file,
      FileSystemEntityType.notFound,
    }.contains(await _type(lock))) {
      throw const FormatException('Invalid publisher lock');
    }
    final handle = await lock.open(mode: FileMode.append);
    try {
      await handle.lock(FileLock.exclusive);
      final staging = await root.createTemp('.upload-');
      try {
        await apply(staging);
      } finally {
        await staging.delete(recursive: true);
      }
    } finally {
      await handle.close();
    }
  }
}
