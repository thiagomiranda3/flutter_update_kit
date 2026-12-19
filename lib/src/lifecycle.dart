// Desktop lifecycle for signed installer feeds. The host owns exit approval
// and persistence. A normal quit never starts a download or kills a process.
part of '../flutter_update_kit.dart';

enum WindowsInstaller { interactive, inno, nsis }

class AutoUpdater {
  final UpdateKit kit;
  final bool autoDownload;
  final bool autoInstallOnAppQuit;
  final WindowsInstaller windowsInstaller;
  final Future<bool> Function() prepareToQuit;
  final Future<void> Function() quit;
  final Future<void> Function(Update update)? onSparkle;
  Future<Update?>? _check;
  Future<void>? _download;
  Future<bool>? _install;
  String? _downloading;
  bool _handedOff = false;
  Update? _offer;

  AutoUpdater(
    this.kit, {
    required this.prepareToQuit,
    required this.quit,
    this.autoDownload = true,
    this.autoInstallOnAppQuit = false,
    this.windowsInstaller = WindowsInstaller.interactive,
    this.onSparkle,
  });

  Stream<UpdateEvent> get events => kit.events;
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

  void cancel() => kit.cancel();

  /// Explicit restart after user approval. Returns false on veto or no
  /// staged installer. The quit hook runs only after successful handoff.
  Future<bool> quitAndInstall() => _begin(true);

  /// Invoke from the application's final exit guard after other vetoes.
  /// Returns true when the host may exit. It never calls quit recursively.
  Future<bool> onExitRequested() {
    if (_handedOff) return Future.value(true);
    if (!autoInstallOnAppQuit || _check != null || _download != null) {
      return Future.value(true);
    }
    return _begin(false);
  }

  Future<bool> _begin(bool restart) {
    if (_handedOff) return Future.value(true);
    if (_check != null || _download != null) return Future.value(false);
    return _install ??= _perform(restart).whenComplete(() => _install = null);
  }

  Future<bool> _perform(bool restart) async {
    final staged = await kit.pendingInstaller();
    if (staged == null) return !restart;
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
