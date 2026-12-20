// Desktop adapter for manual, cancellable installer downloads.
import 'dart:io';

import 'package:http/http.dart' as http;

import '../flutter_update_kit.dart';
import 'platform_contract.dart';

/// Bridges a dedicated signed installer updater to PlatformUpdates.
/// The session owns the updater, including disposal of its kit.
class InstallerDriver extends PlatformDriver
    implements
        PausableDownload,
        CheckCooldown,
        InstallerStaging,
        TransferMetrics,
        DriverShutdown {
  final AutoUpdater _updater;

  /// Optional reference file for differential transfer.
  final File? reuseFrom;

  /// Read local transfer state when checking for an available installer.
  final bool previewDownload;

  /// Require fresh consent before a transfer can exceed a smaller estimate.
  final bool confirmLargerDownload;
  (String, String)? _fallback;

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
    this.confirmLargerDownload = false,
  }) {
    if (_updater.autoDownload || _updater.autoInstallOnAppQuit) {
      throw ArgumentError(
        'InstallerDriver requires manual download and install',
      );
    }
  }

  @override
  Duration get checkCooldown => _updater.kit.nextCheckDelay();

  int? _speed;

  @override
  int? get bytesPerSecond => _speed;

  @override
  Stream<StoreProgress> get progress => _updater.events
      .where(
        (event) =>
            event.phase == Phase.downloading || event.phase == Phase.ready,
      )
      .map((event) {
        _speed = event.bytesPerSecond;
        return (
          phase: event.phase == Phase.ready ? 'staged' : 'downloading',
          bytes: event.received,
          total: event.total,
          error: 0,
        );
      });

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
    final r = value.release;
    final asset = r.installer!;
    if (value.installerReady || _fallback != (r.version, asset.digest)) {
      _fallback = null;
    }
    final full = _fallback != null && _updater.resumableBytes == 0;
    final estimate =
        !full &&
            (previewDownload || confirmLargerDownload) &&
            !value.installerReady
        ? await _updater.kit.estimateDownload(value, reuseFrom: reuseFrom)
        : null;
    _approved = value;
    return _checked = PlatformOffer(
      r.version,
      notes: r.notes,
      totalBytes: asset.size,
      downloadedBytes: value.installerReady
          ? asset.size
          : _updater.resumableBytes,
      estimatedDownloadBytes: full ? asset.size : estimate?.bytes,
      requiresFullDownload: full,
      phase: value.installerReady ? 'ready' : 'idle',
      mandatory: r.requiredAt(DateTime.now()),
      mandatoryAfter: r.mandatoryAfter,
    );
  }

  @override
  Future<bool> stage(PlatformOffer offer) => _request(offer, install: false);

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) =>
      _request(offer, install: true);

  Future<bool> _request(PlatformOffer offer, {required bool install}) async {
    final approved = _approved;
    if (approved == null ||
        !identical(_checked, offer) ||
        !identical(_updater.available, approved)) {
      throw StateError('Stale installer');
    }
    if (approved.installerReady) {
      if (!install) throw StateError('Installer already staged');
      return _updater.quitAndInstall(expected: approved.release);
    }
    _downloading = true;
    _cancelled = false;
    try {
      await _updater.downloadUpdate(
        reuseFrom: reuseFrom,
        maxTransferBytes: confirmLargerDownload
            ? offer.estimatedDownloadBytes
            : null,
        useDifferential: !offer.requiresFullDownload,
      );
    } on TransferLimitException {
      if (!confirmLargerDownload ||
          offer.estimatedDownloadBytes == offer.totalBytes) {
        rethrow;
      }
      _fallback = (offer.version, approved.artifact!.digest);
      _approved = null;
      _checked = null;
      throw const RecheckDownload();
    } on http.RequestAbortedException {
      if (!_cancelled) rethrow;
      return false;
    } finally {
      _downloading = false;
    }
    if (_cancelled) return false;
    if (!install) {
      _checked = null;
      _approved = null;
      return true;
    }
    return _updater.quitAndInstall(expected: approved.release);
  }

  @override
  Future<void> drain() => _updater.kit.close();

  @override
  void dispose() {
    cancelDownload();
    _updater.kit.dispose();
  }
}
