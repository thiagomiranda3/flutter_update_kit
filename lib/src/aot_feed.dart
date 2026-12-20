// Explicit opt-in: ordinary clients continue to use the native fallback.
// Feed verification covers delivery. The independent runner key covers code.
part of 'core.dart';

/// Why a host may need the signed full release instead of its code patch.
enum AotFallbackReason {
  /// The runner, baseline or relative download size rules out the patch.
  incompatible,

  /// The signed patch file was missing from the release.
  unavailable,

  /// The patch transfer exhausted the configured transport retries.
  transfer,
}

/// Result of [CodePushFeed.stageAotOrFallback]. No result implies a restart.
enum AotDelivery {
  /// The runner accepted the patch for a later launch.
  patchStaged,

  /// A verified installer is ready for the host's normal exit guard.
  installerStaged,

  /// The host's native Sparkle flow was requested.
  sparkleRequested,

  /// The host did not authorize the native fallback.
  declined,

  /// The offer was withdrawn or replaced. No fallback was started.
  changed,
}

/// Bounded transport for a signed code-only update before the next launch.
extension CodePushFeed on UpdateKit {
  /// Whether this host can prefer the patch to the ordinary native offer.
  /// [current] denotes the exact bundled baseline. [runningVersion] is the
  /// code actually executing, including any previously confirmed patch.
  /// [UpdateKit.maxAotPatchBytes] bounds the full signed file even if a
  /// previous attempt has already received part of it.
  bool canStageAot(Update update, {required String runningVersion}) {
    final release = update.release;
    final patch = release.aot;
    return !Platform.isAndroid &&
        !Platform.isIOS &&
        patch != null &&
        (maxAotPatchBytes == null || patch.size <= maxAotPatchBytes!) &&
        release.sequence >= minimumSequence &&
        release.target == target &&
        release.app == app &&
        release.channel == channel &&
        release.baseline == current &&
        release.abi == abi &&
        _version(runningVersion) >= _version(current) &&
        _version(runningVersion) < _version(release.version) &&
        (release.installer == null || patch.size < release.installer!.size);
  }

  Future<bool> _allowedAot(Release release) async {
    final policy = await _policy();
    return release.sequence >= minimumSequence &&
        policy != null &&
        policy._sameRelease(release) &&
        !policy.revoked.contains(release.version) &&
        await installationCohort() < policy.rollout;
  }

  /// Tries the approved patch, then asks separately before a native fallback.
  /// Use only with a checked offer that has a code patch. Pass the executing
  /// code version, including confirmed patches, as [runningVersion].
  ///
  /// Only incompatibility, a missing patch or exhausted transport retries can
  /// trigger [approveFallback]. Cancellation, integrity errors, insufficient
  /// space and runner errors propagate. The same signed release must still be
  /// eligible before and after approval. Keep callbacks independent of this
  /// kit, which is locked until completion. [onSparkle] owns native consent
  /// and must still validate the build offered by the appcast. Cancelling
  /// releases the kit while [approveFallback] is pending. The host owns
  /// dismissing any open prompt. Late decisions are ignored.
  ///
  /// Set [preferSmallerTransfer] to compare remaining bytes with the native
  /// installer, including [reuseFrom], cache and resumable prefixes. On a
  /// tie or smaller installer, ask for native approval with reason
  /// [AotFallbackReason.incompatible]. The host should allow for a full
  /// download if ranges fail. [maxTransferBytes] limits the combined patch
  /// and fallback payload requests, including partial attempts. A refused
  /// request throws [TransferLimitException]. For a Sparkle release use
  /// [stageAot] to limit the patch alone and handle native consent separately.
  Future<AotDelivery> stageAotOrFallback(
    Update update, {
    required String runningVersion,
    required Future<void> Function(Uint8List bytes) stage,
    required Future<bool> Function(Update native, AotFallbackReason reason)
    approveFallback,
    Future<void> Function(Update native)? onSparkle,
    File? reuseFrom,
    bool preferSmallerTransfer = false,
    int? maxTransferBytes,
  }) => _run(() async {
    if (maxTransferBytes != null && update.kind == UpdateKind.sparkle) {
      throw ArgumentError('Sparkle controls its own transfer budget');
    }
    final budget = maxTransferBytes == null
        ? null
        : _TransferBudget(maxTransferBytes);
    final release = update.release;
    _require(
      !update.stagedAot &&
          release.aot != null &&
          _version(runningVersion) >= _version(current) &&
          _version(runningVersion) < _version(release.version),
      'Expected a newer code patch offer',
    );
    final attempt = await _tryAot(
      update,
      runningVersion,
      stage,
      fallback: true,
      budget: budget,
      preferSmallerTransfer: preferSmallerTransfer,
      reuseFrom: reuseFrom,
    );
    if (attempt.changed) return AotDelivery.changed;
    final reason = attempt.reason;
    if (reason == null) return AotDelivery.patchStaged;

    final native = await _refreshAot(update);
    if (native == null) return AotDelivery.changed;
    if (native.kind == UpdateKind.sparkle && onSparkle == null) {
      throw StateError('Bind onSparkle for native fallback');
    }
    final abort = Completer<void>();
    _requests.add(abort);
    final bool approved;
    try {
      approved = await Future.any([
        abort.future.then((_) => false),
        Future<bool>.sync(() => approveFallback(native, reason)),
      ]);
    } finally {
      _requests.remove(abort);
    }
    _checkAotCancellation();
    if (!approved) return AotDelivery.declined;
    final fresh = await _refreshAot(update);
    if (fresh == null) return AotDelivery.changed;
    if (fresh.kind == UpdateKind.sparkle) {
      await onSparkle!(fresh);
      return AotDelivery.sparkleRequested;
    }
    await _download(fresh, reuseFrom: reuseFrom, budget: budget);
    return AotDelivery.installerStaged;
  });

  /// Download and verify a code patch, then invoke the trusted host staging
  /// callback. This never runs code or quits. The callback must verify the
  /// runner signature and base again, e.g. MacAotUpdates.stage. Returns false
  /// before transfer for incompatible builds. On rejection or network failure,
  /// the caller can still request the original native offer after a fresh check.
  /// [maxTransferBytes] applies to patch payload requests across retries.
  /// A patch over [UpdateKit.maxAotPatchBytes] returns false before transfer.
  Future<bool> stageAot(
    Update update, {
    required String runningVersion,
    required Future<void> Function(Uint8List bytes) stage,
    int? maxTransferBytes,
  }) => _run(() async {
    final attempt = await _tryAot(
      update,
      runningVersion,
      stage,
      fallback: false,
      budget: maxTransferBytes == null
          ? null
          : _TransferBudget(maxTransferBytes),
    );
    if (attempt.changed) throw StateError('AOT offer changed. Check again');
    return attempt.reason == null;
  });

  void _checkAotCancellation() {
    if (_closed || _cancelled) throw http.RequestAbortedException(feed);
  }

  Future<Update?> _refreshAot(Update expected) async {
    _checkAotCancellation();
    final next = await _check(manual: true, restoreInstaller: false);
    _checkAotCancellation();
    if (next == null ||
        next.kind != expected.kind ||
        !next.release._sameRelease(expected.release)) {
      return null;
    }
    await _checkAotSelection(next, next.release);
    _checkAotCancellation();
    return next;
  }

  Future<void> _checkAotSelection(Update update, Release release) async {
    final state = await _read();
    _require(
      (github?._owns(update._directory, release.version) ??
              (update._directory == feed.resolve('.'))) &&
          _select(release, state) == update.kind &&
          _trial == null &&
          !['pending', 'trial', 'installer'].any(state.containsKey) &&
          _version(release.version) > _version(state['floor'] ?? current) &&
          _version(release.version) >= _version(state['staged'] ?? current) &&
          await _allowedAot(release),
      'Incompatible or superseded AOT offer',
    );
  }

  Future<({bool changed, AotFallbackReason? reason})> _tryAot(
    Update update,
    String runningVersion,
    Future<void> Function(Uint8List bytes) stage, {
    required bool fallback,
    required _TransferBudget? budget,
    bool preferSmallerTransfer = false,
    File? reuseFrom,
  }) async {
    final release = await _verify(update._envelope);
    final compatible = canStageAot(update, runningVersion: runningVersion);
    const incompatible = (
      changed: false,
      reason: AotFallbackReason.incompatible,
    );
    const changed = (changed: true, reason: null);
    if (!compatible && !fallback) return incompatible;
    await _checkAotSelection(update, release);
    if (!compatible) return incompatible;
    final patch = release.aot!;
    final id = 'aot-${patch.digest}';
    if (preferSmallerTransfer && update.kind == UpdateKind.installer) {
      final native = await _estimateDownload(update, release, reuseFrom);
      final saved = await _savedBytes(id, patch);
      _checkAotCancellation();
      if (native.bytes <= patch.size - saved) return incompatible;
    }
    final selected = recheckAot ? await _refreshAot(update) : update;
    if (selected == null) return changed;
    final file = _file('$id.aot');
    try {
      if (fallback &&
          selected._assets.isNotEmpty &&
          !selected._assets.containsKey(patch.name)) {
        return (changed: false, reason: AotFallbackReason.unavailable);
      }
      // Narrow the catch to network transfer. Once the runner was called
      // it may already have committed, even if its response was lost.
      final _TransferMeter meter;
      try {
        meter = await _transfer(
          selected,
          id,
          file,
          null,
          alternate: patch,
          budget: budget,
        );
      } catch (error) {
        if (!fallback || _closed || _cancelled) rethrow;
        if (error is _MissingFile) {
          return (changed: false, reason: AotFallbackReason.unavailable);
        }
        if (_temporary(error)) {
          return (changed: false, reason: AotFallbackReason.transfer);
        }
        rethrow;
      }
      final bytes = await _readInWorker(
        _readPayload(file.path, patch.size, patch.digest),
      );
      if (recheckAot && await _refreshAot(selected) == null) return changed;
      _require(await _allowedAot(release), 'AOT policy changed');
      if (_cancelled || _closed) throw http.RequestAbortedException(feed);
      await stage(bytes);
      _emit(
        Phase.ready,
        received: patch.size,
        total: patch.size,
        transferred: meter.transferred,
        bytesPerSecond: meter.speed,
        version: release.version,
        update: Update._(
          release,
          update.kind,
          update._envelope,
          update._directory,
          update._assets,
          stagedAot: true,
        ),
      );
      return (changed: false, reason: null);
    } finally {
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // The native handoff result takes precedence over scratch cleanup.
      }
    }
  }
}
