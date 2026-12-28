// Run from an external launcher. The two immutable installs and the journal
// belong to the launcher, outside both apps. No executable path from a feed.
/// External A/B launch supervision with a bounded readiness handshake.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

import 'src/core.dart' show HostLifecycle;
import 'src/readiness.dart';

/// Signals that the child has mounted and initialized its persistent services.
Future<void> reportHealthy() async {
  final ticket = Platform.environment['UPDATE_TRIAL'];
  if (ticket == null) return;
  stdout.writeln('UPDATE_READY $ticket');
  await stdout.flush();
}

/// An immutable application tree and its detached publisher signature.
class BundleSlot {
  /// Local directory owned by this slot or profile store.
  final Directory root;

  /// Semantic version signed for this slot.
  final String version;

  /// Base64-encoded publisher attestation.
  final String signature;

  /// Describes a candidate without executing it.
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

/// An offline host can render a repair screen without executing either slot.
class RecoveryRequired implements Exception {
  /// Human-readable reason both slots could not be used.
  final String reason;

  /// Signals that the host must offer repair instead of restarting again.
  const RecoveryRequired(this.reason);
  @override
  String toString() => 'Recovery required: $reason';
}

/// The parent holds the only writer lock. Migrations run on a private copy.
/// Retain both versions for manual recovery instead of overwriting user data.
class MigrationProfiles {
  /// Local directory owned by this slot or profile store.
  final Directory root;

  /// Optional preflight for space on the profile volume.
  final Future<int> Function(Directory directory)? freeBytes;

  /// Additional free bytes for schema changes beyond the snapshot itself.
  final int reserveBytes;

  /// Stores private copies under a launcher-owned root.
  const MigrationProfiles(this.root, {this.freeBytes, this.reserveBytes = 0});

  /// Initial profile used before any migration trial.
  Directory get original => Directory(p.join(root.absolute.path, 'original'));

  static final _trialName = RegExp(r'^trial-[a-zA-Z0-9_-]+$');

  Future<Directory> _resolve(String? name) async {
    if (name != null && !MigrationProfiles._trialName.hasMatch(name)) {
      throw const RecoveryRequired('Invalid profile reference');
    }
    final data = name == null
        ? original
        : Directory(p.join(root.absolute.path, name));
    if (await FileSystemEntity.type(data.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const RecoveryRequired('Missing profile');
    }
    return data;
  }

  Future<int> _measure(Directory source, {int? limit}) async {
    var bytes = 0;
    await for (final node in source.list(recursive: true, followLinks: false)) {
      if (node is Directory) continue;
      if (node is! File) {
        throw const RecoveryRequired(
          'Profiles must contain only files and directories',
        );
      }
      final total = bytes + await node.length();
      if (total < bytes) {
        throw const RecoveryRequired('Profile size exceeds supported range');
      }
      bytes = total;
      // Only the explicit preview needs an exact total on a full volume.
      if (limit != null && bytes > limit) break;
    }
    return bytes;
  }

  Future<int> _capacity() async {
    final probe = freeBytes;
    if (reserveBytes < 0 || probe == null) {
      throw ArgumentError('A profile reserve needs a valid space check');
    }
    final available = await probe(root);
    if (available < 0) {
      throw const FileSystemException('Invalid profile space estimate');
    }
    return available;
  }

  Future<Directory> _fork(Directory source) async {
    if (freeBytes != null || reserveBytes != 0) {
      final limit = await _capacity() - reserveBytes;
      if (limit < 0 || await _measure(source, limit: limit) > limit) {
        throw const FileSystemException('Not enough room to copy the profile');
      }
    }
    final copy = await root.absolute.createTemp('trial-');
    try {
      await for (final node in source.list(
        recursive: true,
        followLinks: false,
      )) {
        final path = p.join(
          copy.path,
          p.relative(node.path, from: source.path),
        );
        if (node is Directory) {
          await Directory(path).create(recursive: true);
        } else if (node is File) {
          await File(path).parent.create(recursive: true);
          await node.copy(path);
        } else {
          throw const RecoveryRequired(
            'Profiles must contain only files and directories',
          );
        }
      }
      return copy;
    } catch (_) {
      await _discardUnused(copy);
      rethrow;
    }
  }

  // Only for a fresh scratch tree that no child has ever opened.
  Future<void> _discardUnused(Directory copy) async {
    try {
      await copy.delete(recursive: true);
    } on FileSystemException {
      // Keep the original failure and the last confirmed profile.
    }
  }
}

/// Selected version, whether recovery was needed and child exit code.
typedef LaunchResult = ({String version, bool rolledBack, int exitCode});

/// Result of checking a slot without launching its executable.
enum SlotIntegrity {
  /// The current file inventory and configured platform checks passed.
  verified,

  /// The installation directory or a required path was missing.
  missing,

  /// The inventory or platform policy rejected this installation.
  invalid,

  /// A local read or platform service failed. Retry before repairing.
  unavailable,
}

/// Which configured installation the local journal references.
enum JournalSelection {
  /// No journal has been committed.
  initial,

  /// The base installation is recorded.
  base,

  /// The upgraded installation is recorded.
  candidate,

  /// The journal references a different signed installation.
  other,

  /// The journal was invalid or could not be read.
  unreadable,
}

/// Read-only assessment from the external launcher. A verified slot can
/// still fail startup or have a prior rejection. The two journal flags
/// are null when the journal is unreadable.
typedef InstallationReport = ({
  SlotIntegrity base,
  SlotIntegrity candidate,
  JournalSelection selected,
  bool? interruptedTrial,
  bool? candidateRejected,
});

/// Only a missing or damaged selected installation can be restored in place.
/// Never guess a version during an interrupted migration or journal error.
BundleSlot? repairTarget(
  InstallationReport report,
  BundleSlot base,
  BundleSlot candidate,
) {
  if (report.interruptedTrial != false) return null;
  const repairable = {SlotIntegrity.missing, SlotIntegrity.invalid};
  return switch (report.selected) {
    JournalSelection.initial ||
    JournalSelection.base when repairable.contains(report.base) => base,
    JournalSelection.candidate
        when report.candidateRejected == false &&
            repairable.contains(report.candidate) =>
      candidate,
    _ => null,
  };
}

/// How a profile directory relates to the current recovery journal.
enum ProfileRole {
  /// Selected for the next ordinary launch.
  active,

  /// Referenced by the journal as the previous profile.
  previous,

  /// Unselected. This copy may still contain edits made after an upgrade.
  retained,
}

/// Profile directory basename and logical size. Contents remain private.
typedef ProfileSummary = ({String name, ProfileRole role, int bytes});

/// Snapshot cost for the selected profile, excluding filesystem overhead.
/// The reserve is separate from the logical size of the files to copy.
typedef ProfileCopyPreview = ({
  int requiredBytes,
  int availableBytes,
  int reserveBytes,
  bool fits,
});

/// A validated manual rollback target. A later rollback rechecks both the
/// launcher journal and the previous installation before selecting it.
typedef RollbackPreview = ({
  String currentVersion,
  String rollbackVersion,
  bool restoresProfile,
});

/// Controls one verified application process and its recovery journal.
class BundleSupervisor {
  /// Expected app identifier and executable path relative to each slot.
  final String app, entry;

  /// Persistent launcher state outside both bundles.
  final File journal;

  /// Pinned publisher key for bundle verification.
  final SimplePublicKey key;

  /// Time allowed for the child's readiness acknowledgment.
  final Duration timeout;

  /// Observation period after readiness before the launch is committed.
  final Duration probation;

  /// Consecutive failures allowed before requesting repair.
  final int failureLimit;

  /// Optional profile snapshot provider for migration trials.
  final MigrationProfiles? profiles;

  /// Optional launcher notifications for startup failures and committed
  /// rollbacks. Health markers belong to the application in each profile.
  final HostLifecycle? lifecycle;

  /// Additional native trust check required before launching a slot.
  final Future<bool> Function(BundleSlot)? platformCheck;

  /// Configures the launcher, failure budget and startup health checks.
  BundleSupervisor({
    required this.app,
    required this.entry,
    required this.journal,
    required this.key,
    this.timeout = const Duration(seconds: 45),
    this.probation = const Duration(seconds: 10),
    this.failureLimit = 1,
    this.profiles,
    this.platformCheck,
    this.lifecycle,
  });

  /// Checks the complete file inventory and any host platform trust callback.
  Future<void> verifySlot(BundleSlot slot) => _verify(slot);

  Future<void> _verify(BundleSlot slot) async {
    if (platformCheck != null && !await platformCheck!(slot)) {
      throw const FormatException('Platform verification failed');
    }
    await _verifyInventory(slot);
  }

  Future<void> _verifyInventory(BundleSlot slot) async {
    final inventory = await _inventory(slot.root, app, slot.version, entry);
    if (!await Ed25519().verify(
      inventory,
      signature: Signature(base64Decode(slot.signature), publicKey: key),
    )) {
      throw const FormatException('Unauthenticated bundle');
    }
  }

  Future<void> _save(Map<String, dynamic> state) async {
    final tmp = File('${journal.path}.next');
    final type = await FileSystemEntity.type(tmp.path, followLinks: false);
    if (type == FileSystemEntityType.file) {
      await tmp.delete();
    } else if (type != FileSystemEntityType.notFound) {
      throw const RecoveryRequired('Invalid temporary journal');
    }
    await tmp.create(exclusive: true);
    await tmp.writeAsString(jsonEncode(state), flush: true);
    await tmp.rename(journal.path);
  }

  // An advisory OS lock need not distinguish two callers in one isolate.
  // Hold both guards until all child and journal work is finished.
  static final _owners = <String>{};

  Future<T> _exclusive<T>(Future<T> Function() action) async {
    await journal.parent.create(recursive: true);
    final path = p.join(
      await journal.parent.resolveSymbolicLinks(),
      '${p.basename(journal.path)}.lock',
    );
    if (!_owners.add(path)) {
      throw const RecoveryRequired('Launcher already running');
    }
    try {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.file) {
        throw const RecoveryRequired('Invalid launcher lock');
      }
      final lock = await File(path).open(mode: FileMode.append);
      try {
        try {
          await lock.lock(FileLock.exclusive);
        } on FileSystemException {
          throw const RecoveryRequired('Could not acquire launcher lock');
        }
        return await action();
      } finally {
        await lock.close();
      }
    } finally {
      _owners.remove(path);
    }
  }

  /// Check both installations independently under the launcher lock.
  /// No children start and no profiles are opened. Does not repair files,
  /// change the journal or authorize a future launch.
  Future<InstallationReport> inspectInstallations(
    BundleSlot base,
    BundleSlot candidate,
  ) => _exclusive(() => _inspectPair(base, candidate));

  Future<InstallationReport> _inspectPair(
    BundleSlot base,
    BundleSlot candidate,
  ) async {
    Map<String, dynamic>? state;
    try {
      state = await _readJournal();
    } on RecoveryRequired {
      // Report both slots even if the journal needs separate repair.
    } on FileSystemException {
      // Access may be temporarily unavailable.
    }
    final active = state?['active'];
    final selected = state == null
        ? JournalSelection.unreadable
        : active == null
        ? JournalSelection.initial
        : active == base.signature
        ? JournalSelection.base
        : active == candidate.signature
        ? JournalSelection.candidate
        : JournalSelection.other;
    return (
      base: await _inspectSlot(base),
      candidate: await _inspectSlot(candidate),
      selected: selected,
      interruptedTrial: state?.containsKey('trial'),
      candidateRejected: state == null
          ? null
          : state['rejected'] == candidate.signature,
    );
  }

  /// Restore the exact signed version already selected by the launcher.
  ///
  /// The host must first obtain consent for [expected] and privately prepare
  /// [replacement] beside that slot. This consumes the replacement by rename.
  /// A damaged tree is retained under a new directory returned to the caller.
  /// Never delete the journal or change profiles to make a repair succeed.
  /// The launcher must own the slot directories and exclude outside writers.
  Future<Directory?> restoreSelectedInstallation(
    BundleSlot base,
    BundleSlot candidate, {
    required InstallationReport expected,
    required Directory replacement,
  }) => _exclusive(() async {
    final report = await _inspectPair(base, candidate);
    final slot = repairTarget(report, base, candidate);
    if (slot == null || expected != report) {
      throw const RecoveryRequired('Review the current installation status');
    }
    final parent = await slot.root.parent.resolveSymbolicLinks();
    if (await FileSystemEntity.type(replacement.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        !p.equals(parent, await replacement.parent.resolveSymbolicLinks())) {
      throw const RecoveryRequired('Expected a private sibling directory');
    }
    // Resolve parent aliases even if a slot or the profile store is missing.
    // Include launcher-owned lock and scratch files in the exclusion set.
    Future<String> location(FileSystemEntity node) async {
      final path = p.normalize(node.absolute.path);
      final name = p.join(
        await Directory(p.dirname(path)).resolveSymbolicLinks(),
        p.basename(path),
      );
      return Platform.isLinux ? name : name.toLowerCase();
    }

    final protected = <String>[];
    for (final node in <FileSystemEntity>[
      base.root,
      candidate.root,
      replacement,
      journal,
      File('${journal.path}.next'),
      File('${journal.path}.lock'),
      if (profiles != null) profiles!.root,
    ]) {
      final name = await location(node);
      if (protected.any(
        (a) => p.equals(a, name) || p.isWithin(a, name) || p.isWithin(name, a),
      )) {
        throw const RecoveryRequired('Overlapping recovery paths');
      }
      protected.add(name);
    }
    final incoming = BundleSlot(replacement, slot.version, slot.signature);
    await _verify(incoming);
    if (await _inspectPair(base, candidate) != expected) {
      throw const RecoveryRequired('Installation changed during repair');
    }
    final kind = await FileSystemEntity.type(
      slot.root.path,
      followLinks: false,
    );
    Directory? retained;
    if (kind == FileSystemEntityType.directory) {
      final archive = await Directory(parent).createTemp('.retained-');
      retained = await slot.root.rename(p.join(archive.path, 'damaged'));
    } else if (kind != FileSystemEntityType.notFound) {
      throw const RecoveryRequired('Expected a regular installation directory');
    }
    try {
      await replacement.rename(slot.root.path);
      try {
        await _verify(slot);
      } catch (_) {
        await slot.root.rename(replacement.path);
        rethrow;
      }
    } catch (_) {
      if (retained != null &&
          await FileSystemEntity.type(slot.root.path, followLinks: false) ==
              FileSystemEntityType.notFound) {
        await retained.rename(slot.root.path);
      }
      rethrow;
    }
    return retained;
  });

  Future<SlotIntegrity> _inspectSlot(BundleSlot slot) async {
    try {
      final type = await FileSystemEntity.type(
        slot.root.path,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) return SlotIntegrity.missing;
      if (type != FileSystemEntityType.directory) return SlotIntegrity.invalid;
      await _verify(slot);
      return SlotIntegrity.verified;
    } on PathNotFoundException {
      return SlotIntegrity.missing;
    } on FormatException {
      return SlotIntegrity.invalid;
    } on IOException {
      return SlotIntegrity.unavailable;
    } on RecoveryRequired {
      return SlotIntegrity.unavailable;
    }
  }

  /// List selected and retained profiles under the launcher lock. This
  /// checks directories and counts logical bytes without opening the files.
  /// It never selects or deletes a profile. A retained directory may
  /// contain the user's only copy of edits or an incomplete migration.
  Future<List<ProfileSummary>> listProfiles() => _exclusive(() async {
    final store = profiles;
    if (store == null) throw StateError('Profile storage is not configured');
    final state = await _readJournal();
    if (state.containsKey('trial')) {
      throw const RecoveryRequired(
        'Resolve interrupted trial before inspection',
      );
    }
    if (await FileSystemEntity.type(store.root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const RecoveryRequired('Invalid profile store');
    }
    final active = state['profile'] as String? ?? 'original';
    final previous = state.containsKey('previousProfile')
        ? state['previousProfile'] as String? ?? 'original'
        : null;
    if (active == previous) {
      throw const RecoveryRequired('Conflicting profiles');
    }
    final result = <ProfileSummary>[];
    await for (final node in store.root.list(followLinks: false)) {
      final name = p.basename(node.path);
      if (name != 'original' && !MigrationProfiles._trialName.hasMatch(name)) {
        continue;
      }
      if (node is! Directory) {
        throw const RecoveryRequired('Invalid profile directory');
      }
      final role = name == active
          ? ProfileRole.active
          : name == previous
          ? ProfileRole.previous
          : ProfileRole.retained;
      result.add((name: name, role: role, bytes: await store._measure(node)));
    }
    if (!result.any((item) => item.role == ProfileRole.active) ||
        (previous != null &&
            !result.any((item) => item.role == ProfileRole.previous))) {
      throw const RecoveryRequired('Missing profile');
    }
    result.sort((a, b) => a.name.compareTo(b.name));
    return List<ProfileSummary>.unmodifiable(result);
  });

  /// Estimates a fresh migration copy with the app closed. Requires a
  /// profile store and free-space probe. Does not check either executable,
  /// start a trial, create a profile or change the recovery journal.
  /// Actual launch always checks the volume again.
  Future<ProfileCopyPreview> previewProfileCopy() => _exclusive(() async {
    final store = profiles;
    if (store == null || store.freeBytes == null) {
      throw StateError('Profile preview requires storage and a space probe');
    }
    final state = await _readJournal();
    if (state.containsKey('trial')) {
      throw const RecoveryRequired('Resolve interrupted trial before preview');
    }
    final source = await store._resolve(state['profile']);
    final bytes = await store._measure(source);
    final available = await store._capacity();
    return (
      requiredBytes: bytes,
      availableBytes: available,
      reserveBytes: store.reserveBytes,
      fits: available - store.reserveBytes >= bytes,
    );
  });

  /// Checks whether the exact confirmed upgrade can be reverted without
  /// changing the selection or launching either app. Use with the app closed.
  Future<RollbackPreview> previewRollback(
    BundleSlot base,
    BundleSlot expected,
  ) => _exclusive(() async {
    final state = await _manualSelection(base, expected);
    final restoresProfile = state['profile'] != null;
    await _selectPrevious(state, base, expected);
    return (
      currentVersion: expected.version,
      rollbackVersion: base.version,
      restoresProfile: restoresProfile,
    );
  });

  Future<Map<String, dynamic>> _manualSelection(
    BundleSlot base,
    BundleSlot expected,
  ) async {
    final state = await _readJournal();
    if (state['active'] != expected.signature ||
        state['previous'] != base.signature ||
        state.containsKey('trial') ||
        Version.parse(expected.version) <= Version.parse(base.version)) {
      throw const RecoveryRequired('No matching confirmed upgrade');
    }
    return state;
  }

  /// Selects the verified predecessor and its saved profile for the next
  /// launch. Call from the external launcher with the app stopped. No
  /// data is deleted or merged. Legacy journals lack the predecessor
  /// attestation and need a new confirmed upgrade before manual rollback.
  Future<void> rollbackConfirmed(BundleSlot base, BundleSlot expected) =>
      _exclusive(() async {
        final state = await _manualSelection(base, expected);
        await _restore(state, base, expected);
      });

  Future<void> _restore(
    Map<String, dynamic> state,
    BundleSlot base,
    BundleSlot candidate,
  ) async {
    await _selectPrevious(state, base, candidate);
    await _save(state);
    await lifecycle?.reportRollback(base.version, rejected: candidate.version);
  }

  // Mutates only the private in-memory snapshot supplied by the caller.
  Future<void> _selectPrevious(
    Map<String, dynamic> state,
    BundleSlot base,
    BundleSlot candidate,
  ) async {
    final previous = state['previous'];
    if (previous != null && previous != base.signature) {
      throw const RecoveryRequired('Wrong predecessor for recovery');
    }
    // Verify both inputs before committing the rollback. A damaged backup
    // must leave the existing selection intact for an offline repair.
    if (!await _usable(base)) {
      throw const RecoveryRequired('Invalid rollback installation');
    }
    final store = profiles;
    if (state.containsKey('profile')) {
      if (store == null || !state.containsKey('previousProfile')) {
        throw const RecoveryRequired('Missing rollback profile reference');
      }
      await store._resolve(state['previousProfile']);
      state['profile'] = state.remove('previousProfile');
    } else if (store != null) {
      await store._resolve(null);
    }
    state.remove('previous');
    state.remove('failures');
    state['active'] = base.signature;
    state['rejected'] = candidate.signature;
  }

  /// Start the original signed bundle before any upgrade has been staged.
  /// Never bypass an existing journal or switch back to the initial profile.
  Future<LaunchResult> runInitial(
    BundleSlot base, {
    Map<String, String> environment = const {},
  }) => _exclusive(() async {
    if ((await _readJournal()).isNotEmpty) {
      throw const RecoveryRequired('Restore the configured upgrade slots');
    }
    final original = await profiles?._resolve(null);
    final result = await _runBase(base, {
      ...environment,
      if (original != null) 'UPDATE_PROFILE': original.path,
    });
    return (
      version: result.version,
      rolledBack: false,
      exitCode: result.exitCode,
    );
  });

  /// The caller supplies a previously trusted base and a candidate. Keep the
  /// launcher alive so stdout cannot break and concurrent launches are fenced.
  Future<LaunchResult> run(
    BundleSlot base,
    BundleSlot candidate, {
    Map<String, String> environment = const {},
  }) async {
    if (Version.parse(candidate.version) <= Version.parse(base.version) ||
        failureLimit < 1 ||
        timeout <= Duration.zero ||
        probation.isNegative) {
      throw ArgumentError('Invalid upgrade or startup policy');
    }
    return _exclusive(() async {
      final state = await _readJournal();
      final active = state['active'];
      if (active != null &&
          active != base.signature &&
          active != candidate.signature) {
        throw const RecoveryRequired('Missing last confirmed install');
      }
      if (state.containsKey('profile') && profiles == null) {
        throw const RecoveryRequired('Profile manager required');
      }
      if (state.remove('trial') case final String previous) {
        state['rejected'] = previous;
        await _save(state);
        if (previous == candidate.signature) {
          await lifecycle?.reportFailure(
            candidate.version,
            previous: base.version,
          );
          await lifecycle?.reportRollback(
            base.version,
            rejected: candidate.version,
          );
        }
      }
      final approved = active == candidate.signature;
      final store = profiles;
      final current = await store?._resolve(state['profile']);
      Map<String, String> withData(Directory? profile) => {
        ...environment,
        if (profile != null) 'UPDATE_PROFILE': profile.path,
      };
      if (!approved && !await _usable(base)) {
        throw const RecoveryRequired('No trusted fallback for trial');
      }
      if (state['rejected'] != candidate.signature || approved) {
        final verified = await _usable(candidate);
        Process? child;
        Directory? data = current;
        if (verified) {
          if (!approved) {
            if (store != null) {
              try {
                data = await store._fork(current!);
              } on FileSystemException {
                // The candidate never started. Keep it eligible for retry
                // after the user frees disk space or repairs permissions.
                return await _runBase(base, withData(current));
              }
            }
            state['active'] = base.signature;
          }
          // A failed read or journal write before launch must not consume a
          // trial or accumulate copies of the user's private profile.
          var ready = approved;
          if (!approved) {
            try {
              // A slow snapshot can outlive the initial inventory check.
              if (store == null ||
                  await _usable(candidate, inventoryOnly: true)) {
                state['trial'] = candidate.signature;
                await _save(state);
                ready = true;
              }
            } finally {
              if (!ready && store != null) await store._discardUnused(data!);
            }
          }
          if (ready) child = await _launch(candidate, withData(data));
        }
        if (child != null) {
          final early = await child.exitCode
              .then<int?>((code) => code)
              .timeout(probation, onTimeout: () => null);
          if (early == null || early == 0) {
            if (!approved || state.containsKey('failures')) {
              state.remove('trial');
              state.remove('failures');
              if (!approved) {
                state['previous'] = base.signature;
                if (data != null) {
                  state['previousProfile'] = state['profile'];
                  state['profile'] = p.basename(data.path);
                }
              }
              state['active'] = candidate.signature;
              // The child may still be writing its profile. If confirmation
              // fails, retain ownership until exit before permitting recovery.
              try {
                await _save(state);
              } on FileSystemException {
                await child.exitCode;
                throw const RecoveryRequired(
                  'Could not persist launch confirmation',
                );
              } catch (_) {
                await child.exitCode;
                rethrow;
              }
            }
            return (
              version: candidate.version,
              rolledBack: false,
              exitCode: early ?? await child.exitCode,
            );
          }
        }
        state.remove('trial');
        await lifecycle?.reportFailure(
          candidate.version,
          previous: base.version,
        );
        final failures =
            1 + (state['failures']?[candidate.signature] as int? ?? 0);
        if (verified && failures < failureLimit) {
          state['failures'] = {candidate.signature: failures};
          await _save(state);
          throw const RecoveryRequired(
            'Startup failed. Retry before reverting',
          );
        }
        if (approved) {
          await _restore(state, base, candidate);
        } else {
          state['active'] = base.signature;
          state['rejected'] = candidate.signature;
          state.remove('failures');
          await _save(state);
          await lifecycle?.reportRollback(
            base.version,
            rejected: candidate.version,
          );
        }
      }
      return await _runBase(
        base,
        withData(await store?._resolve(state['profile'])),
      );
    });
  }

  Future<LaunchResult> _runBase(
    BundleSlot base,
    Map<String, String> environment,
  ) async {
    if (!await _usable(base)) {
      throw const RecoveryRequired('Invalid rollback installation');
    }
    final previous = await _launch(base, environment);
    if (previous == null) throw const RecoveryRequired('Base failed startup');
    final result = await previous.exitCode;
    if (result != 0) {
      throw const RecoveryRequired('Base exited unsuccessfully');
    }
    return (version: base.version, rolledBack: true, exitCode: result);
  }

  Future<Map<String, dynamic>> _readJournal() async {
    final type = await FileSystemEntity.type(journal.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return {};
    if (type != FileSystemEntityType.file || await journal.length() > 65536) {
      throw const RecoveryRequired('Invalid activation journal');
    }
    bool signature(Object? value) =>
        value is String &&
        value.length == 88 &&
        base64Decode(value).length == 64;
    try {
      final state = jsonDecode(await journal.readAsString());
      if (state is! Map<String, dynamic> || !signature(state['active'])) {
        throw const RecoveryRequired('Missing active installation');
      }
      for (final slot in ['trial', 'rejected', 'previous']) {
        if (state.containsKey(slot) && !signature(state[slot])) {
          throw const RecoveryRequired('Invalid journal slot');
        }
      }
      for (final slot in ['profile', 'previousProfile']) {
        final name = state[slot];
        if (name != null &&
            (name is! String || !MigrationProfiles._trialName.hasMatch(name))) {
          throw const RecoveryRequired('Invalid journal profile');
        }
      }
      if (state['previous'] == state['active'] ||
          state['trial'] == state['active'] ||
          (state.containsKey('previousProfile') &&
              !state.containsKey('profile')) ||
          (state['previousProfile'] != null &&
              state['previousProfile'] == state['profile'])) {
        throw const RecoveryRequired('Conflicting recovery selections');
      }
      final failures = state['failures'];
      if (failures != null &&
          (failures is! Map<String, dynamic> ||
              failures.length != 1 ||
              !signature(failures.keys.single) ||
              failures.values.single is! int ||
              (failures.values.single as int) < 1)) {
        throw const RecoveryRequired('Invalid journal failure count');
      }
      return state;
    } on FormatException {
      throw const RecoveryRequired('Unreadable activation journal');
    }
  }

  Future<bool> _usable(BundleSlot slot, {bool inventoryOnly = false}) async {
    try {
      if (inventoryOnly) {
        await _verifyInventory(slot);
      } else {
        await _verify(slot);
      }
      return true;
    } on FormatException {
      return false;
    } on PathNotFoundException {
      return false;
    } on FileSystemException {
      // A locked file or unavailable drive says nothing about the health of
      // the release. Keep its exact selection and profile for a later retry.
      throw const RecoveryRequired('Could not read installation. Retry later');
    }
  }

  Future<Process?> _launch(
    BundleSlot slot,
    Map<String, String> environment,
  ) async {
    try {
      return await _start(slot, environment);
    } on ProcessException {
      return null;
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
    // App Sandbox can reject extension issuance for aliased paths such as
    // /var/folders on macOS. Use the canonical root checked by _inventory.
    final root = Platform.isMacOS
        ? await slot.root.resolveSymbolicLinks()
        : slot.root.absolute.path;
    final child = await Process.start(
      p.join(root, entry),
      const [],
      environment: {...environment, 'UPDATE_TRIAL': token},
    );
    final ready = Completer<bool>();
    void complete(bool value) {
      if (!ready.isCompleted) ready.complete(value);
    }

    final marker = ReadinessLine(token);
    // Continue draining both pipes for the child's lifetime. Native logs
    // need no text decoding and must not influence an accepted handshake.
    unawaited(child.stderr.drain<void>().catchError((Object _) {}));
    child.stdout.listen(
      (bytes) {
        if (!ready.isCompleted && marker.add(bytes)) complete(true);
      },
      onError: (Object error) => complete(false),
      onDone: () => complete(marker.atEnd),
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
