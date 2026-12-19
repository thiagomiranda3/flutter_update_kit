// Desktop lifecycle for signed installer feeds. The host owns exit approval
// and persistence. A normal quit never starts a download or kills a process.
part of 'core.dart';

/// Locally configured Windows installer command-line conventions.
enum WindowsInstaller {
  /// Show the installer UI.
  interactive,

  /// Use Inno Setup silent flags.
  inno,

  /// Use the NSIS silent switch.
  nsis,
}

/// Coalesces concurrent requests and coordinates user-approved exit.
class AutoUpdater {
  /// Feed and transfer engine for this controller.
  final UpdateKit kit;

  /// Stages eligible updates as soon as a check succeeds.
  final bool autoDownload;

  /// Hands off a staged installer at the final exit guard.
  final bool autoInstallOnAppQuit;

  /// Host-selected EXE profile.
  final WindowsInstaller windowsInstaller;

  /// Flushes user data and can veto installation by returning false.
  final Future<bool> Function() prepareToQuit;

  /// Requests shutdown after a successful explicit handoff.
  final Future<void> Function() quit;

  /// Delegates native macOS delivery to the host.
  final Future<void> Function(Update update)? onSparkle;
  Future<Update?>? _check;
  Future<void>? _download;
  Future<bool>? _install;
  Release? _expected;
  String? _downloading;
  bool _handedOff = false;
  Update? _offer;

  /// Creates a lifecycle controller without starting a timer.
  AutoUpdater(
    this.kit, {
    required this.prepareToQuit,
    required this.quit,
    this.autoDownload = true,
    this.autoInstallOnAppQuit = false,
    this.windowsInstaller = WindowsInstaller.interactive,
    this.onSparkle,
  });

  /// Events emitted by the underlying kit.
  Stream<UpdateEvent> get events => kit.events;

  /// Latest check result, cleared when the next check starts.
  Update? get available => _offer;

  /// Coalesce simultaneous calls so startup and manual checks cannot stage
  /// duplicate installers. The first request determines the skip policy.
  Future<Update?> checkForUpdates({bool manual = false, File? reuseFrom}) {
    if (_install != null || _handedOff) {
      return Future.error(StateError('Installation started'));
    }
    return _check ??= _checkOnce(
      manual,
      reuseFrom,
    ).whenComplete(() => _check = null);
  }

  Future<Update?> _checkOnce(bool manual, File? reuseFrom) async {
    await _download;
    _offer = null;
    final update = await kit.check(manual: manual);
    _offer = update;
    if (autoDownload && update != null) {
      await downloadUpdate(reuseFrom: reuseFrom);
    }
    return update;
  }

  /// Downloads the current offer once, sharing concurrent calls.
  Future<void> downloadUpdate({File? reuseFrom}) {
    final offer = _offer;
    if (offer == null || _install != null || _handedOff) {
      return Future.error(StateError('No available update'));
    }
    if (_download != null && _downloading != offer.release.version) {
      return Future.error(StateError('Another download is in progress'));
    }
    _downloading = offer.release.version;
    return _download ??=
        Future<void>.sync(() async {
          if (offer.kind == UpdateKind.sparkle) {
            final dispatch = onSparkle;
            if (dispatch == null) {
              throw StateError('Bind onSparkle to the native macOS updater');
            }
            await dispatch(offer);
          } else {
            await kit.download(offer, reuseFrom: reuseFrom);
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

  /// Cancels the current transfer.
  void cancel() => kit.cancel();

  /// Explicit restart after user approval. Returns false on veto or no
  /// staged installer. The quit hook runs only after successful handoff.
  /// Pass [expected] to bind consent to the release displayed by the host.
  Future<bool> quitAndInstall({Release? expected}) => _begin(true, expected);

  /// Invoke from the application's final exit guard after other vetoes.
  /// Returns true when the host may exit. It never calls quit recursively.
  Future<bool> onExitRequested() {
    if (_handedOff) return Future.value(true);
    if (!autoInstallOnAppQuit || _check != null || _download != null) {
      return Future.value(true);
    }
    return _begin(false);
  }

  Future<bool> _begin(bool restart, [Release? expected]) {
    if (_handedOff) return Future.value(true);
    if (_check != null || _download != null) return Future.value(false);
    if (_install != null) {
      if (expected != null && _expected?._sameRelease(expected) != true) {
        return Future.value(false);
      }
      return _install!;
    }
    _expected = expected;
    return _install = _perform(restart, expected).whenComplete(() {
      _expected = null;
      _install = null;
    });
  }

  Future<bool> _perform(bool restart, Release? expected) async {
    final staged = await kit.pendingInstaller();
    if (staged == null) return !restart;
    if (expected != null && !expected._sameRelease(staged)) {
      throw StateError('Staged installer differs from approval');
    }
    if (!await prepareToQuit()) return false;
    await kit.launchInstaller(
      restart: restart,
      windowsInstaller: windowsInstaller,
      expected: staged,
    );
    _handedOff = true;
    if (restart) await quit();
    return true;
  }
}
