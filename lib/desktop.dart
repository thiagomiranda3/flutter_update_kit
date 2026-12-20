// Host-owned updater session. Bind onExitRequested after all existing vetoes.
/// A scheduled desktop session with an application-owned shutdown policy.
///
/// {@canonicalFor installer_driver.InstallerDriver}
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_update_kit/diagnostics.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:http/http.dart' as http;

import 'src/platform_session.dart' as binding show setup;

export 'src/installer_driver.dart' show InstallerDriver;

/// Owns the check timer and diagnostics for one updater.
class FlutterUpdateKit {
  /// Creates a Flutter platform session immediately. The optional startup
  /// check runs after a frame. Import setup.dart in cross-platform hosts.
  static const setup = binding.setup;

  /// Use for explicit checks, downloads and installation after user consent.
  final AutoUpdater updater;

  /// Recent progress and failures for this session.
  final UpdateDiagnostics diagnostics;
  final Duration? _interval;
  final File? _reuseFrom;
  final void Function(Object)? _onError;
  Timer? _timer;
  bool _checking = false;
  bool _paused = false;
  bool _closed = false;
  Future<void>? _closing;

  FlutterUpdateKit._(
    this.updater,
    this._interval,
    this._reuseFrom,
    this._onError,
  ) : diagnostics = UpdateDiagnostics(updater.kit);

  /// Starts the session. Pass a null checkInterval to disable recurring checks.
  static Future<FlutterUpdateKit> initialize({
    required UpdateKit kit,
    required Future<bool> Function() prepareToQuit,
    HostLifecycle? lifecycle,
    required Future<void> Function() quit,
    bool autoDownload = true,
    FutureOr<bool> Function(Update)? allowAutoDownload,
    int? maxAutoDownloadBytes,
    bool autoInstallOnAppQuit = false,
    WindowsInstaller windowsInstaller = WindowsInstaller.interactive,
    Future<void> Function(Update)? onSparkle,
    Duration? checkInterval = const Duration(hours: 6),
    bool immediately = true,
    File? reuseFrom,
    void Function(Object)? onError,
  }) async {
    if (checkInterval != null && checkInterval.inMilliseconds < 1) {
      throw ArgumentError.value(checkInterval);
    }
    final session = FlutterUpdateKit._(
      AutoUpdater(
        kit,
        prepareToQuit: prepareToQuit,
        lifecycle: lifecycle,
        quit: quit,
        autoDownload: autoDownload,
        allowAutoDownload: allowAutoDownload,
        maxAutoDownloadBytes: maxAutoDownloadBytes,
        autoInstallOnAppQuit: autoInstallOnAppQuit,
        windowsInstaller: windowsInstaller,
        onSparkle: onSparkle,
      ),
      checkInterval,
      reuseFrom,
      onError,
    );
    if (immediately) {
      await session._check();
    } else {
      session._schedule();
    }
    return session;
  }

  /// Whether a new automatic check is enabled after the current one.
  bool get checksEnabled => !_closed && !_paused && _interval != null;

  /// Suspend automatic checks. Any active operation may still complete.
  void pauseChecks() {
    _paused = true;
    _timer?.cancel();
  }

  /// Resume a configured schedule after a fresh interval.
  void resumeChecks() {
    if (!_paused || _closed) return;
    _paused = false;
    _schedule();
  }

  void _schedule() {
    if (!checksEnabled || _checking) return;
    _timer = Timer(
      updater.kit.nextCheckDelay(_interval!),
      () => unawaited(_check()),
    );
  }

  Future<void> _check() async {
    if (_closed || _paused || _checking) return;
    if (_interval != null && updater.kit.nextCheckDelay() > Duration.zero) {
      _schedule();
      return;
    }
    _checking = true;
    try {
      await updater.checkForUpdates(reuseFrom: _reuseFrom);
    } on http.RequestAbortedException {
      // User pauses and cancellations are already recorded in diagnostics.
    } on Object catch (error) {
      if (!_closed) _onError?.call(error);
    } finally {
      _checking = false;
    }
    _schedule();
  }

  /// Ask after other exit vetoes and honor a false result.
  Future<bool> onExitRequested() => updater.onExitRequested();

  /// Cancels scheduling, closes diagnostics and disposes the underlying kit.
  /// Waits for the active kit operation to release storage. Do not await
  /// this inside an operation callback. See [UpdateKit.close].
  Future<void> close() => _closing ??= _shutdown();

  Future<void> _shutdown() async {
    _closed = true;
    _timer?.cancel();
    await Future.wait([diagnostics.close(), updater.kit.close()]);
  }
}
