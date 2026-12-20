// Shared lifecycle for manual checks, setup and the Flutter prompt.
import 'dart:async';

import 'setup_stub.dart'
    if (dart.library.js_interop) 'web_driver.dart'
    if (dart.library.ui) 'native_driver.dart'
    show createDriver;
import 'setup_stub.dart'
    if (dart.library.ui) 'setup_frame.dart'
    show afterFirstFrame;
import 'platform_contract.dart';
import 'check_history.dart';
import 'platform_status.dart';

part 'setup_binding.dart';
part 'platform_schedule.dart';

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
  String? _version;
  Duration? _interval;
  Timer? _timer;
  DateTime? _nextCheck;
  bool _prompt = false;
  bool _waitingForFrame = false;
  void Function(PlatformOffer?)? _onChecked;
  void Function(Object)? _onError;

  /// Set or disable periodic headless checks. Configure a mounted prompt
  /// through its checkInterval instead. A running operation finishes first.
  void setCheckInterval(Duration? interval) {
    if (_disposed || _prompt) {
      throw StateError('Session closed or prompt owned');
    }
    _validateInterval(interval);
    if (_interval == interval) return;
    _interval = interval;
    _schedule();
    _notify();
  }

  CheckHistory? _history;
  DateTime? _lastAttempt, _lastSuccess;
  DateTime? _resumeFrom, _resumeRetryAt;
  Object? _error;
  StoreProgress? _sample;
  int? _speed;
  bool? _ready;
  final _statuses = StreamController<PlatformStatus>.broadcast();
  final _progress = StreamController<StoreProgress>.broadcast(sync: true);
  StreamSubscription<StoreProgress>? _subscription;

  /// Selects the adapter for this platform.
  ///
  /// Pass the installed version (including +build for web), the two-letter
  /// App Store country on iOS and [desktop] for Windows and Linux.
  PlatformUpdates({
    required String version,
    String country = 'US',
    DesktopFeed? desktop,
  }) : _driver = createDriver(version, country, desktop),
       _version = version;

  /// Uses an alternate delivery backend, for example a local test store.
  PlatformUpdates.withDriver(this._driver, {this._version});

  /// Current state, including the result of a check made before subscribing.
  PlatformStatus get status {
    final wait = nextCheckDelay();
    return PlatformStatus(
      currentVersion: _version,
      offer: _offer,
      operation: _disposed
          ? PlatformOperation.closed
          : _checking != null
          ? PlatformOperation.checking
          : _applying == null
          ? PlatformOperation.idle
          : _action!.stageOnly
          ? PlatformOperation.staging
          : PlatformOperation.applying,
      lastAttempt: _lastAttempt,
      lastSuccess: _lastSuccess,
      nextCheck: _nextCheck,
      retryAt: wait > Duration.zero ? DateTime.now().toUtc().add(wait) : null,
      error: _error,
      progress: _sample,
      bytesPerSecond: _speed,
      pendingRestart: _ready,
    );
  }

  /// Broadcast transitions. Use [status] for the initial value.
  Stream<PlatformStatus> get statuses {
    _observe();
    return _statuses.stream;
  }

  void _notify() {
    if (_statuses.hasListener && !_disposed) _statuses.add(status);
  }

  // Fan out one driver subscription. Forward progress synchronously so
  // listeners can still cancel before the next transfer step.
  void _observe() {
    if (_disposed || _subscription != null) return;
    _subscription = _driver.progress.listen(
      (event) {
        if (_disposed) return;
        _sample = event;
        _speed = switch (_driver) {
          final TransferMetrics driver => driver.bytesPerSecond,
          _ => null,
        };
        switch (event.phase) {
          case 'staged' || 'ready':
            _ready = true;
          case 'installed' || 'downloading' || 'cancelled' || 'failed':
            _ready = false;
        }
        _notify();
        _progress.add(event);
      },
      onError: (Object error, StackTrace stack) {
        if (_disposed) return;
        _error = error;
        _notify();
        _progress.addError(error, stack);
      },
      onDone: () => unawaited(_progress.close()),
    );
  }

  /// Whether disposal has begun. No further operations can be started.
  bool get isClosed => _disposed;

  /// Last verified offer, cleared on refresh or accepted handoff.
  PlatformOffer? get available => _offer;

  /// Delay for a scheduled check. An adapter can extend [minimum] when
  /// all feed origins are cooling down. Manual checks remain explicit.
  Duration nextCheckDelay([Duration minimum = Duration.zero]) {
    if (minimum.isNegative) throw ArgumentError.value(minimum, 'minimum');
    if (_resumeRetryAt case final retry? when !_disposed) {
      final remaining = retry.difference(DateTime.now());
      if (remaining > minimum) minimum = remaining;
    }
    if (_driver case final CheckCooldown driver when !_disposed) {
      final wait = driver.checkCooldown;
      if (wait > minimum) return wait;
    }
    return minimum;
  }

  /// Native Play progress or assembled bytes for desktop installer downloads.
  Stream<StoreProgress> get progress {
    _observe();
    return _progress.stream;
  }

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
    _sample = null;
    _speed = null;
    _ready = null;
    _error = null;
    if (!_prompt) _cancelTimer();
    _resumeFrom = null;
    _resumeRetryAt = null;
    _lastAttempt = DateTime.now().toUtc();
    // A host callback can synchronously reenter the session.
    final pending = Completer<PlatformOffer?>();
    _checking = pending.future;
    _notify();
    pending.complete(_check());
    return pending.future;
  }

  Future<PlatformOffer?> _check() async {
    var current = false;
    try {
      _observe();
      final offer = await _driver.check();
      if (_disposed) throw StateError('Session closed');
      _lastSuccess = DateTime.now().toUtc();
      current = offer == null;
      if (offer?.phase == 'ready') {
        _ready = true;
      } else if (supportsStaging || offer?.flexible == true) {
        _ready = false;
      }
      if (offer != null &&
          (offer.phase == 'downloading' || offer.phase == 'ready')) {
        _sample = (
          phase: offer.phase,
          bytes: offer.downloadedBytes,
          total: offer.totalBytes,
          error: 0,
        );
      }
      return _offer = offer;
    } on Object catch (error) {
      if (!_disposed) _error = error;
      rethrow;
    } finally {
      if (!_disposed && _history != null) {
        final cooldown = _history!.resumeSchedule && _error != null
            ? nextCheckDelay()
            : Duration.zero;
        _history!.record(
          _lastAttempt!,
          _lastSuccess,
          current: current,
          retryAt: cooldown > Duration.zero
              ? DateTime.now().toUtc().add(cooldown)
              : null,
        );
      }
      _checking = null;
      _schedule();
      _notify();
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
    if (!_prompt) _cancelTimer();
    _action = action;
    final pending = Completer<bool>();
    _applying = pending.future;
    _error = null;
    _speed = null;
    if (offer.phase == 'idle') _sample = null;
    _notify();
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
      if (accepted && !_disposed) {
        _offer = null;
        if (stageOnly) {
          _ready = true;
        } else if (offer.phase == 'ready' || _sample?.phase != 'ready') {
          _ready = null;
        }
      }
      return accepted;
    } on RecheckDownload {
      _offer = null;
      return false;
    } on Object catch (error) {
      if (!_disposed) _error = error;
      rethrow;
    } finally {
      _applying = null;
      _action = null;
      _schedule();
      _notify();
    }
  }

  /// Stops new requests and waits for the current driver operation to
  /// settle and any history writes to flush. A store or external installer may continue after handoff.
  /// Observe errors on the operation itself. Use [dispose] inside host
  /// callbacks, since awaiting their own completion would block shutdown.
  Future<void> close() => _closing ??= _shutdown();

  Future<void> _shutdown() async {
    final active = _checking ?? _applying;
    dispose();
    if (active != null) {
      try {
        await active;
      } on Object {
        // Preserve the outcome on the original check, stage or apply future.
      }
    }
    if (_driver case final DriverShutdown driver) await driver.drain();
    await _history?.flush();
  }

  /// Releases the native event subscription and any owned HTTP connections.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelTimer();
    _onChecked = null;
    _onError = null;
    _offer = null;
    _sample = null;
    _speed = null;
    _ready = null;
    _error = null;
    unawaited(_subscription?.cancel());
    // A progress listener may synchronously dispose its session.
    scheduleMicrotask(() => unawaited(_progress.close()));
    unawaited(_statuses.close());
    _driver.dispose();
  }
}
