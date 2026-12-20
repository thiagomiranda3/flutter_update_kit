// Desktop lifecycle for signed installer feeds. The host owns exit approval
// and persistence. A normal quit never starts a download or kills a process.
part of 'core.dart';

enum _ExitAction { onQuit, installAndExit, installAndRestart }

/// Coalesces concurrent requests and coordinates user-approved exit.
class AutoUpdater {
  /// Feed and transfer engine for this controller.
  final UpdateKit kit;

  /// Stages eligible updates as soon as a check succeeds.
  final bool autoDownload;

  /// Optional host policy for automatic transfers, for example when on
  /// a metered connection. False leaves the offer available for explicit
  /// [downloadUpdate]. The decision is bounded by [UpdateKit.timeout].
  final FutureOr<bool> Function(Update)? allowAutoDownload;

  /// Optional per-attempt limit for automatic payload requests. Offers
  /// estimated above this limit and Sparkle handoffs stay manual.
  final int? maxAutoDownloadBytes;

  /// Hands off a staged installer at the final exit guard.
  final bool autoInstallOnAppQuit;

  /// Host-selected EXE profile.
  final WindowsInstaller windowsInstaller;

  /// Optional host hooks run before [prepareToQuit]. The running app
  /// reports its own health separately after the installer completes.
  final HostLifecycle? lifecycle;

  /// Flushes user data and can veto installation by returning false.
  final Future<bool> Function() prepareToQuit;

  /// Requests shutdown after a successful explicit handoff.
  final Future<void> Function() quit;

  /// Delegates native macOS delivery to the host.
  final Future<void> Function(Update update)? onSparkle;
  Future<Update?>? _check;
  Future<void>? _download;
  Future<TransferEstimate>? _planning;
  Completer<void>? _decision;
  Future<bool>? _install;
  Release? _expected;
  _ExitAction? _action;
  String? _downloading;
  bool _handedOff = false;
  Update? _offer;

  /// Creates a lifecycle controller without starting a timer.
  AutoUpdater(
    this.kit, {
    required this.prepareToQuit,
    this.lifecycle,
    required this.quit,
    this.autoDownload = true,
    this.allowAutoDownload,
    this.maxAutoDownloadBytes,
    this.autoInstallOnAppQuit = false,
    this.windowsInstaller = WindowsInstaller.interactive,
    this.onSparkle,
  }) {
    if (maxAutoDownloadBytes != null && maxAutoDownloadBytes! < 0) {
      throw ArgumentError.value(maxAutoDownloadBytes, 'maxAutoDownloadBytes');
    }
  }

  /// Events emitted by the underlying kit.
  Stream<UpdateEvent> get events => kit.events;

  /// Latest check result, cleared when the next check starts.
  Update? get available => _offer;

  /// Coalesce simultaneous calls so startup and manual checks cannot stage
  /// duplicate installers. The first request determines the skip policy
  /// and whether to check only. Set [checkOnly] to review the offer without
  /// starting a download or requesting a native Sparkle handoff.
  Future<Update?> checkForUpdates({
    bool manual = false,
    File? reuseFrom,
    bool checkOnly = false,
  }) {
    if (_install != null || _handedOff) {
      return Future.error(StateError('Installation started'));
    }
    return _check ??= _checkOnce(
      manual,
      reuseFrom,
      checkOnly,
    ).whenComplete(() => _check = null);
  }

  Future<Update?> _checkOnce(
    bool manual,
    File? reuseFrom,
    bool checkOnly,
  ) async {
    // Enter kit.check synchronously when idle so cancel() immediately after
    // checkForUpdates() cannot be lost to a later operation reset.
    final active = _download;
    if (active != null) {
      final epoch = kit._cancelEpoch;
      await active;
      if (kit._cancelEpoch != epoch) {
        throw http.RequestAbortedException(kit.feed);
      }
    }
    _offer = null;
    final update = await kit.check(manual: manual);
    _offer = update;
    if (checkOnly || !autoDownload || update == null) return update;
    // Let the asynchronous available event reach subscribers before any
    // automatic transfer or irreversible native handoff.
    await Future<void>.value();
    if (kit._closed || kit._cancelled) return update;
    final explicit = _download;
    if (explicit != null) {
      await explicit;
      return update;
    }
    final allow = allowAutoDownload;
    if (allow != null) {
      final abort = _decision = Completer<void>();
      kit._requests.add(abort);
      try {
        final accepted = await Future.any([
          abort.future.then((_) => false),
          Future<bool>.sync(() => allow(update)),
        ]).timeout(kit.timeout);
        if (!accepted || abort.isCompleted || kit._closed || kit._cancelled) {
          return update;
        }
      } finally {
        kit._requests.remove(abort);
        _decision = null;
      }
    }
    final limit = maxAutoDownloadBytes;
    if (limit != null) {
      if (update.kind == UpdateKind.sparkle) return update;
      if (update.artifact!.size > limit) {
        final TransferEstimate estimate;
        try {
          final planning = kit.estimateDownload(update, reuseFrom: reuseFrom);
          _planning = planning;
          estimate = await planning;
        } finally {
          _planning = null;
        }
        final requested = _download;
        if (requested != null) {
          await requested;
          return update;
        }
        if (kit._closed || kit._cancelled || estimate.bytes > limit) {
          return update;
        }
      }
    }
    await downloadUpdate(reuseFrom: reuseFrom, maxTransferBytes: limit);
    return update;
  }

  /// Downloads the current offer once, sharing concurrent calls.
  /// The first caller sets [maxTransferBytes] for the shared attempt.
  /// Explicit requests do not inherit [maxAutoDownloadBytes].
  /// Set [useDifferential] to false to bypass chunk and block reuse.
  Future<void> downloadUpdate({
    File? reuseFrom,
    int? maxTransferBytes,
    bool useDifferential = true,
  }) {
    final offer = _offer;
    if (offer == null || _install != null || _handedOff) {
      return Future.error(StateError('No available update'));
    }
    if (_download != null && _downloading != offer.release.version) {
      return Future.error(StateError('Another download is in progress'));
    }
    if (maxTransferBytes != null &&
        (maxTransferBytes < 0 || offer.kind == UpdateKind.sparkle)) {
      return Future.error(
        ArgumentError.value(maxTransferBytes, 'maxTransferBytes'),
      );
    }
    // An explicit request supersedes a pending background decision.
    final decision = _decision;
    if (decision != null && !decision.isCompleted) decision.complete();
    _downloading = offer.release.version;
    return _download ??=
        Future<void>.sync(() async {
          final planning = _planning;
          if (planning != null) {
            final epoch = kit._cancelEpoch;
            await planning;
            if (kit._closed || kit._cancelEpoch != epoch) {
              throw http.RequestAbortedException(kit.feed);
            }
          }
          if (offer.kind == UpdateKind.sparkle) {
            final dispatch = onSparkle;
            if (dispatch == null) {
              throw StateError('Bind onSparkle to the native macOS updater');
            }
            await dispatch(offer);
          } else {
            await kit.download(
              offer,
              reuseFrom: reuseFrom,
              maxTransferBytes: maxTransferBytes,
              useDifferential: useDifferential,
            );
          }
        }).whenComplete(() {
          _download = null;
          _downloading = null;
        });
  }

  /// True if a resumable prefix can be retained when stopping this download.
  bool get canPauseDownload => _download != null && kit.canPauseDownload;

  /// Requests a pause. Await the current operation before [downloadUpdate].
  bool pauseDownload() => canPauseDownload && kit.pauseDownload();

  /// Saved prefix discovered during a fresh check or an accepted pause.
  /// This is a progress hint. The server can still require a full download.
  int get resumableBytes {
    final event = kit.lastEvent;
    final update = event?.update;
    if (event == null ||
        event.received == 0 ||
        update == null ||
        (event.phase != Phase.available && event.error is! DownloadPaused) ||
        _offer?.kind != update.kind ||
        (!identical(_offer, update) &&
            _offer?.release._sameRelease(update.release) != true)) {
      return 0;
    }
    return event.received;
  }

  /// Whether this offer has an interrupted transfer, including after restart.
  bool get canResumeDownload => resumableBytes > 0;

  /// Cancels a check or transfer and vetoes installation during a pending
  /// save. A native installer or Sparkle handoff cannot be recalled.
  void cancel() => kit.cancel();

  /// Explicit installation after user approval. Returns false on veto,
  /// conflicting exit intent or no staged installer. The quit hook runs
  /// only after successful handoff. Pass [expected] to bind consent to
  /// the displayed release. Set [restart] to false to omit the relaunch
  /// request for AppImage, Inno Setup and NSIS. Interactive installers
  /// and system handlers control their own relaunch behavior.
  Future<bool> quitAndInstall({Release? expected, bool restart = true}) =>
      _begin(
        restart ? _ExitAction.installAndRestart : _ExitAction.installAndExit,
        expected,
      );

  /// Invoke from the application's final exit guard after other vetoes.
  /// Returns true when the host may exit. It never calls quit recursively.
  Future<bool> onExitRequested() {
    if (_handedOff) return Future.value(true);
    // A second quit must not bypass a pending save or launch. Once handed
    // off, the explicit quit callback is allowed through this same guard.
    if (_install != null && _action != _ExitAction.onQuit) {
      return Future.value(false);
    }
    if (!autoInstallOnAppQuit || _check != null || _download != null) {
      return Future.value(true);
    }
    return _begin(_ExitAction.onQuit);
  }

  Future<bool> _begin(_ExitAction action, [Release? expected]) {
    if (_handedOff) return Future.value(true);
    if (_check != null || _download != null) return Future.value(false);
    if (_install != null) {
      if (_action != action ||
          (expected != null && _expected?._sameRelease(expected) != true)) {
        return Future.value(false);
      }
      return _install!;
    }
    _action = action;
    _expected = expected;
    return _install = _perform(action, expected).whenComplete(() {
      _action = null;
      _expected = null;
      _install = null;
    });
  }

  Future<bool> _perform(_ExitAction action, Release? expected) async {
    final epoch = kit._cancelEpoch;
    final staged = await kit.pendingInstaller();
    if (kit._cancelEpoch != epoch) return false;
    if (staged == null) return action == _ExitAction.onQuit;
    if (expected != null && !expected._sameRelease(staged)) {
      throw StateError('Staged installer differs from approval');
    }
    final hooks = lifecycle;
    final restart = action == _ExitAction.installAndRestart;
    try {
      if (hooks != null) {
        for (final phase in [
          HostPhase.beforeUpdate,
          if (restart) HostPhase.restart,
        ]) {
          if (!await hooks._call(phase, staged.version, kit.current) ||
              kit._cancelEpoch != epoch) {
            return false;
          }
        }
      }
      if (!await prepareToQuit() || kit._cancelEpoch != epoch) return false;
      await kit.launchInstaller(
        restart: restart,
        windowsInstaller: windowsInstaller,
        expected: staged,
      );
    } catch (_) {
      await hooks?.reportFailure(staged.version, previous: kit.current);
      rethrow;
    }
    _handedOff = true;
    if (action != _ExitAction.onQuit) await quit();
    return true;
  }
}
