// Public recovery operations mutate one journal under the ordinary kit lock.
// Cached descriptors are authenticated again and never authorize execution.
part of 'core.dart';

/// Snapshot of local module and installer choices, excluding native AOT slots.
/// These are signed descriptors. Boot and installation still revalidate the
/// bytes and current policy. `floor` is the highest confirmed module version.
typedef RecoveryStatus = ({
  String floor,
  Release? pending,
  Release? trial,
  Release? active,
  Release? previous,
  Release? installer,
});

/// Signed selections and local withdrawals read in one kit operation.
typedef RecoverySnapshot = ({RecoveryStatus status, Set<String> revoked});

/// The latest signed policy and when this installation first observed it.
/// The local clock and source flag are advisory. They can be unavailable
/// on older installations. Neither field establishes the publishing time.
typedef PolicyObservation = ({
  Release release,
  DateTime? firstSeenAt,
  bool? offline,
});

/// Explicit offline recovery for data overlays, Dart modules and installers.
extension UpdateRecovery on UpdateKit {
  /// Reverify the locally stored policy without contacting the source.
  /// Returns null until a signed policy with a positive sequence is stored.
  /// Rechecking the same sequence does not reset its local observation time.
  Future<PolicyObservation?> policyObservation() => _run(() async {
    final record = await _readPolicy();
    if (record == null) return null;
    final file = _file('policy.observed');
    try {
      if (await _regularOrAbsent(file) && await file.length() <= 256) {
        final data = jsonDecode(await file.readAsString());
        if (data case {
          'digest': final String digest,
          'time': final String time,
          'offline': final bool offline,
        }) {
          final when = DateTime.tryParse(time);
          if (digest == sha256.convert(utf8.encode(record.wire)).toString() &&
              when != null &&
              when.isUtc &&
              !when.isAfter(DateTime.now())) {
            return (
              release: record.release,
              firstSeenAt: when,
              offline: offline,
            );
          }
        }
      }
    } on FileSystemException {
      // A damaged note cannot affect authenticated recovery decisions.
    } on FormatException {
      // Missing and invalid metadata are both reported as unknown.
    }
    return (release: record.release, firstSeenAt: null, offline: null);
  });

  /// Versions blocked by the latest authenticated policy on this device.
  /// Reads only local state. Refresh with [UpdateKit.check] first to learn
  /// remote withdrawals. External launchers own their separate journals.
  Future<Set<String>> revokedVersions() =>
      _run(() async => (await _policy())?.revoked ?? const <String>{});

  /// Reads signed local selections. Does not consume a trial or access the network.
  Future<RecoveryStatus> recoveryStatus() => _run(_readStatus);

  /// Reads selections and the latest authenticated local policy under the
  /// same lock. Refresh the policy using [UpdateKit.check] when online.
  Future<RecoverySnapshot> recoverySnapshot() => _run(
    () async => (
      status: await _readStatus(),
      revoked: (await _policy())?.revoked ?? const <String>{},
    ),
  );

  Future<RecoveryStatus> _readStatus() async {
    final state = await _read();
    Future<Release?> read(String name) async {
      final id = state[name];
      return id == null ? null : await _cached(id);
    }

    return (
      floor: state['floor'] ?? current,
      pending: await read('pending'),
      trial: await read('trial'),
      active: await read('active'),
      previous: await read('previous'),
      installer: await read('installer'),
    );
  }

  Future<String> _selection(
    Map<String, String> state,
    String slot,
    Release expected,
  ) async {
    final id = state[slot];
    if (id == null || state.containsKey('trial') || _trial != null) {
      throw StateError('Missing selection or trial in progress');
    }
    final release = await _cached(id);
    if (!expected._sameRelease(release)) {
      throw StateError('Selection changed after approval');
    }
    return id;
  }

  /// Discards the exact staged module or installer, without modifying the
  /// active module. A later check may still offer it. This cannot cancel a
  /// handoff already accepted by the OS. Use [UpdateKit.reject] for trials.
  Future<void> discardStaged(Release expected) => _run(() async {
    final state = await _read();
    final slot = state.containsKey('pending') ? 'pending' : 'installer';
    await _selection(state, slot, expected);
    state.remove(slot);
    await _write(state);
    _emit(Phase.rollback, version: expected.version);
  });

  /// Withdraws an already confirmed module for the next boot. Requires the
  /// snapshot's active release. The version floor remains intact to prevent
  /// replay. Boot verifies the preceding module or uses the bundled host.
  /// The application owns live state and data migration.
  Future<void> rollbackModule(Release expected) => _run(() async {
    final state = await _read();
    if (state.containsKey('pending') || state.containsKey('installer')) {
      throw StateError('Discard the staged update first');
    }
    final id = await _selection(state, 'active', expected);
    state.remove('active');
    state['rejected'] = id;
    final previous = state.remove('previous');
    if (previous != null) state['active'] = previous;
    await _write(state);
    _emit(Phase.rollback, version: expected.version);
  });
}
