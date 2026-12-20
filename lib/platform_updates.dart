/// Cross-platform release checks, store handoff and user-approved browser reloads.
library;

import 'dart:async';

import 'src/setup_stub.dart'
    if (dart.library.js_interop) 'src/web_driver.dart'
    if (dart.library.ui) 'src/native_driver.dart'
    show createDriver;
import 'src/platform_contract.dart';

export 'src/github_releases.dart' show GitHubReleases;
export 'src/platform_contract.dart'
    show
        DesktopFeed,
        GitHubDesktopFeed,
        CheckCooldown,
        DownloadControl,
        InstallerStaging,
        PausableDownload,
        PlatformDriver,
        PlatformOffer,
        StoreProgress;
export 'src/windows_installer.dart' show WindowsInstaller;

/// One update session per application. Dispose it when its owning host exits.
///
/// [check] never opens a store. Call [apply] from an explicit user action.
/// For Play flexible updates, check again after a ready event and apply once
/// more to finish installation. Android versions are version codes.
class PlatformUpdates {
  final PlatformDriver _driver;
  Future<PlatformOffer?>? _checking;
  Future<bool>? _applying;
  ({bool stageOnly, bool immediate})? _action;
  PlatformOffer? _offer;
  bool _disposed = false;
  Future<void>? _closing;

  /// Selects the adapter for this platform.
  ///
  /// Pass the installed version (including +build for web), the two-letter
  /// App Store country on iOS and [desktop] for Windows and Linux.
  PlatformUpdates({
    required String version,
    String country = 'US',
    DesktopFeed? desktop,
  }) : _driver = createDriver(version, country, desktop);

  /// Uses an alternate delivery backend, for example a local test store.
  PlatformUpdates.withDriver(this._driver);

  /// Whether disposal has begun. No further operations can be started.
  bool get isClosed => _disposed;

  /// Last verified offer, cleared on refresh or accepted handoff.
  PlatformOffer? get available => _offer;

  /// Delay for a scheduled check. An adapter can extend [minimum] when
  /// all feed origins are cooling down. Manual checks remain explicit.
  Duration nextCheckDelay([Duration minimum = Duration.zero]) {
    if (minimum.isNegative) throw ArgumentError.value(minimum, 'minimum');
    if (_driver case final CheckCooldown driver when !_disposed) {
      final wait = driver.checkCooldown;
      if (wait > minimum) return wait;
    }
    return minimum;
  }

  /// Native Play progress or assembled bytes for desktop installer downloads.
  Stream<StoreProgress> get progress => _driver.progress;

  /// True while a cancellable adapter is downloading an approved update.
  bool get canCancelDownload {
    final driver = _driver;
    return !_disposed &&
        _applying != null &&
        driver is DownloadControl &&
        (driver as DownloadControl).canCancelDownload;
  }

  PausableDownload? get _pausable => switch (_driver) {
    final PausableDownload driver => driver,
    _ => null,
  };

  /// True only while a desktop download has a resumable prefix.
  bool get canPauseDownload =>
      canCancelDownload && _pausable?.canPauseDownload == true;

  /// True after a pause while the same offer remains selected.
  bool get canResumeDownload =>
      !_disposed &&
      _offer != null &&
      _applying == null &&
      _pausable?.canResumeDownload == true;

  /// Keep a resumable prefix. The active [apply] resolves to false. Call it
  /// again after renewed approval. A false result leaves the transfer running.
  bool pauseDownload() => canPauseDownload && _pausable!.pauseDownload();

  /// Stop the current desktop transfer. A cancelled apply resolves to false.
  /// Store-managed installs stay under the control of the operating system.
  bool cancelDownload() =>
      canCancelDownload && (_driver as DownloadControl).cancelDownload();

  /// Coalesces concurrent checks and discards stale results on disposal.
  Future<PlatformOffer?> check() {
    if (_disposed || _applying != null) {
      return Future.error(StateError('Session closed or installing'));
    }
    if (_checking case final inFlight?) return inFlight;
    _offer = null;
    // A host callback can synchronously reenter the session.
    final pending = Completer<PlatformOffer?>();
    _checking = pending.future;
    pending.complete(_check());
    return pending.future;
  }

  Future<PlatformOffer?> _check() async {
    try {
      final offer = await _driver.check();
      if (_disposed) throw StateError('Session closed');
      return _offer = offer;
    } finally {
      _checking = null;
    }
  }

  /// Whether the current adapter supports a separate installer download.
  bool get supportsStaging => !_disposed && _driver is InstallerStaging;

  /// Download the displayed desktop installer without requesting shutdown.
  /// On success, check again for a verified ready offer, now or after a
  /// restart. Use [apply] on that offer only after new user consent.
  /// Cancellation, pause or a required size review returns false.
  Future<bool> stage({required PlatformOffer expected}) =>
      _request(expected, stageOnly: true);

  /// Requests the current offer. True reports handoff, not successful installation.
  ///
  /// With [DesktopFeed.confirmLargerDownload], a larger transfer returns
  /// false and clears [available]. Call [check] and present the new size.
  /// On Google Play set [immediate] for a supported full-screen flow.
  /// Other stores handle their own presentation and restart policy.
  /// Pass the exact [expected] offer shown to the user if consent or saving
  /// can overlap a new check. A superseded offer requires fresh consent.
  Future<bool> apply({bool immediate = false, PlatformOffer? expected}) =>
      _request(expected, immediate: immediate);

  Future<bool> _request(
    PlatformOffer? expected, {
    bool stageOnly = false,
    bool immediate = false,
  }) {
    if (_disposed) return Future.error(StateError('Session closed'));
    if (expected != null && !identical(expected, _offer)) {
      return Future.error(StateError('Offer changed while awaiting approval'));
    }
    final action = (stageOnly: stageOnly, immediate: immediate);
    if (_applying != null) {
      if (_action != action) {
        return Future.error(StateError('A different update action is running'));
      }
      return _applying!;
    }
    final offer = _offer;
    if (_checking != null || offer == null) {
      return Future.error(StateError('Check for updates first'));
    }
    if (stageOnly && (!supportsStaging || offer.phase == 'ready')) {
      return Future.error(StateError('No installer to stage'));
    }
    _action = action;
    final pending = Completer<bool>();
    _applying = pending.future;
    pending.complete(_perform(offer, stageOnly, immediate));
    return pending.future;
  }

  Future<bool> _perform(
    PlatformOffer offer,
    bool stageOnly,
    bool immediate,
  ) async {
    try {
      final accepted = stageOnly
          ? await (_driver as InstallerStaging).stage(offer)
          : await _driver.apply(offer, immediate: immediate);
      if (accepted) _offer = null;
      return accepted;
    } on RecheckDownload {
      _offer = null;
      return false;
    } finally {
      _applying = null;
      _action = null;
    }
  }

  /// Stops new requests and waits for the current driver operation to
  /// settle. A store or external installer may continue after handoff.
  /// Observe errors on the operation itself. Use [dispose] inside host
  /// callbacks, since awaiting their own completion would block shutdown.
  Future<void> close() => _closing ??= _shutdown();

  Future<void> _shutdown() async {
    final active = _checking ?? _applying;
    dispose();
    if (active == null) return;
    try {
      await active;
    } on Object {
      // Preserve the outcome on the original check, stage or apply future.
    }
  }

  /// Releases the native event subscription and any owned HTTP connections.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _offer = null;
    _driver.dispose();
  }
}
