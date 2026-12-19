// Desktop adapter for manual, cancellable installer downloads.
import 'dart:io';

import 'package:http/http.dart' as http;

import '../flutter_update_kit.dart';
import 'platform_contract.dart';

/// Bridges a dedicated signed installer updater to PlatformUpdates.
/// The session owns the updater, including disposal of its kit.
class InstallerDriver extends PlatformDriver
    implements PausableDownload, CheckCooldown {
  final AutoUpdater _updater;

  /// Optional reference file for differential transfer.
  final File? reuseFrom;

  /// Read local transfer state when checking for an available installer.
  final bool previewDownload;

  bool _downloading = false;
  bool _cancelled = false;
  PlatformOffer? _checked;
  Update? _approved;

  /// Takes an idle, manual-only updater. Provide a previous installer or
  /// AppImage as [reuseFrom] to reuse matching blocks during download.
  InstallerDriver(
    this._updater, {
    this.reuseFrom,
    this.previewDownload = false,
  }) {
    if (_updater.autoDownload || _updater.autoInstallOnAppQuit) {
      throw ArgumentError(
        'InstallerDriver requires manual download and install',
      );
    }
  }

  @override
  Duration get checkCooldown => _updater.kit.nextCheckDelay();

  @override
  Stream<StoreProgress> get progress => _updater.events
      .where(
        (event) =>
            event.phase == Phase.downloading || event.phase == Phase.ready,
      )
      .map(
        (event) => (
          phase: event.phase == Phase.ready ? 'staged' : 'downloading',
          bytes: event.received,
          total: event.total,
          error: 0,
        ),
      );

  @override
  bool get canCancelDownload => _downloading && !_cancelled;

  @override
  bool get canPauseDownload => canCancelDownload && _updater.canPauseDownload;

  @override
  bool get canResumeDownload => !_downloading && _updater.canResumeDownload;

  @override
  bool pauseDownload() {
    if (!canPauseDownload || !_updater.pauseDownload()) return false;
    _cancelled = true;
    return true;
  }

  @override
  bool cancelDownload() {
    if (!canCancelDownload) return false;
    _cancelled = true;
    _updater.cancel();
    return true;
  }

  @override
  Future<PlatformOffer?> check() async {
    _checked = null;
    _approved = null;
    final value = await _updater.checkForUpdates();
    if (value == null) return null;
    if (value.kind != UpdateKind.installer) {
      throw StateError('Expected an installer feed');
    }
    final estimate = previewDownload && !value.installerReady
        ? await _updater.kit.estimateDownload(value, reuseFrom: reuseFrom)
        : null;
    _approved = value;
    final r = value.release;
    return _checked = PlatformOffer(
      r.version,
      notes: r.notes,
      totalBytes: r.installer!.size,
      downloadedBytes: value.installerReady
          ? r.installer!.size
          : _updater.resumableBytes,
      estimatedDownloadBytes: estimate?.bytes,
      phase: value.installerReady ? 'ready' : 'idle',
      mandatory: r.requiredAt(DateTime.now()),
      mandatoryAfter: r.mandatoryAfter,
    );
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    final approved = _approved;
    if (approved == null ||
        !identical(_checked, offer) ||
        !identical(_updater.available, approved)) {
      throw StateError('Stale installer');
    }
    if (approved.installerReady) {
      return _updater.quitAndInstall(expected: approved.release);
    }
    _downloading = true;
    _cancelled = false;
    try {
      await _updater.downloadUpdate(reuseFrom: reuseFrom);
    } on http.RequestAbortedException {
      if (!_cancelled) rethrow;
      return false;
    } finally {
      _downloading = false;
    }
    if (_cancelled) return false;
    return _updater.quitAndInstall(expected: approved.release);
  }

  @override
  void dispose() {
    cancelDownload();
    _updater.kit.dispose();
  }
}
