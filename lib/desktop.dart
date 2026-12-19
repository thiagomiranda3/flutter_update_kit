// Host-owned updater session. Bind onExitRequested after all existing vetoes.
import 'dart:async';
import 'dart:io';

import 'package:flutter_update_kit/diagnostics.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

class FlutterUpdateKit {
  final AutoUpdater updater;
  final UpdateDiagnostics diagnostics;
  Timer? _timer;
  bool _closed = false;

  FlutterUpdateKit._(this.updater)
    : diagnostics = UpdateDiagnostics(updater.kit);

  static Future<FlutterUpdateKit> initialize({
    required UpdateKit kit,
    required Future<bool> Function() prepareToQuit,
    required Future<void> Function() quit,
    bool autoDownload = true,
    bool autoInstallOnAppQuit = false,
    WindowsInstaller windowsInstaller = WindowsInstaller.interactive,
    Future<void> Function(Update)? onSparkle,
    Duration? checkInterval = const Duration(hours: 6),
    bool immediately = true,
    File? reuseFrom,
    void Function(Object)? onError,
  }) async {
    if (checkInterval != null && checkInterval <= Duration.zero) {
      throw ArgumentError.value(checkInterval);
    }
    final session = FlutterUpdateKit._(
      AutoUpdater(
        kit,
        prepareToQuit: prepareToQuit,
        quit: quit,
        autoDownload: autoDownload,
        autoInstallOnAppQuit: autoInstallOnAppQuit,
        windowsInstaller: windowsInstaller,
        onSparkle: onSparkle,
      ),
    );
    Future<void> check() async {
      if (session._closed) return;
      try {
        await session.updater.checkForUpdates(reuseFrom: reuseFrom);
      } on Object catch (error) {
        if (!session._closed) onError?.call(error);
      }
    }

    if (immediately) await check();
    if (checkInterval != null) {
      session._timer = Timer.periodic(checkInterval, (_) => unawaited(check()));
    }
    return session;
  }

  Future<bool> onExitRequested() => updater.onExitRequested();
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    await diagnostics.close();
    updater.kit.dispose();
  }
}
