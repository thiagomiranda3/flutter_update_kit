// Optional Flutter UI. Keep navigation and controllers in the host subtree.
/// Optional Flutter controls and state-preserving update surfaces.
library;

import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:http/http.dart' show RequestAbortedException;

export 'launcher_recovery_panel.dart';
export 'recovery_panel.dart';

/// Keeps the original child mounted while applying an optional screen and assets.
class UpdateSurface extends StatelessWidget {
  /// Host subtree whose navigation and form state should survive.
  final Widget child;

  /// Temporary replacement visible above the inactive child.
  final Widget? screen;

  /// Bundle to expose to descendants when the overlay is active.
  final AssetBundle? assets;

  /// Host-validated theme override.
  final ThemeData? theme;

  /// Builds an update boundary around a persistent subtree.
  const UpdateSurface({
    super.key,
    required this.child,
    this.screen,
    this.assets,
    this.theme,
  });

  @override
  Widget build(BuildContext context) => DefaultAssetBundle(
    bundle: assets ?? DefaultAssetBundle.of(context),
    child: Theme(
      data: theme ?? Theme.of(context),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Offstage(
            offstage: screen != null,
            child: ExcludeFocus(
              excluding: screen != null,
              child: TickerMode(enabled: screen == null, child: child),
            ),
          ),
          ?screen,
        ],
      ),
    ),
  );
}

/// Interactive check, progress and activation controls for a desktop session.
class UpdatePanel extends StatefulWidget {
  /// Controller owned by the surrounding application.
  final AutoUpdater updater;

  /// Host callback for applying a staged module.
  final Future<void> Function()? activate;

  /// Optional translation function for panel labels.
  final String Function(String)? translate;

  /// Optional formatter for active and paused progress samples.
  /// The received count measures assembled bytes, including local reuse.
  final String Function(UpdateEvent)? progressLabel;

  /// Optional localized message for a failure. Avoid rendering raw errors,
  /// which may include private file paths or server details.
  final String Function(Object error)? failureLabel;

  /// Connects the controls to an existing updater.
  const UpdatePanel({
    super.key,
    required this.updater,
    this.activate,
    this.translate,
    this.progressLabel,
    this.failureLabel,
  });
  @override
  State<UpdatePanel> createState() => _UpdatePanelState();
}

class _UpdatePanelState extends State<UpdatePanel> {
  StreamSubscription<UpdateEvent>? _events;
  UpdateEvent? _last;
  Timer? _cooldown;
  int _generation = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  void _listen() {
    final generation = ++_generation;
    _busy = false;
    _last = widget.updater.kit.lastEvent;
    _syncCooldown();
    _events = widget.updater.events.listen((event) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _last = event;
        _syncCooldown();
      });
    });
  }

  void _syncCooldown() {
    _cooldown?.cancel();
    _cooldown = null;
    if (_last?.phase != Phase.failed) return;
    final wait = widget.updater.kit.nextCheckDelay();
    if (wait <= Duration.zero) return;
    _cooldown = Timer(wait, () {
      if (mounted) setState(_syncCooldown);
    });
  }

  @override
  void didUpdateWidget(UpdatePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.updater != widget.updater) {
      unawaited(_events?.cancel());
      _listen();
    }
  }

  @override
  void dispose() {
    _cooldown?.cancel();
    unawaited(_events?.cancel());
    super.dispose();
  }

  String _label(String text) => widget.translate?.call(text) ?? text;
  String _failure(Object error) {
    if (widget.failureLabel case final format?) return format(error);
    return _label(switch (error) {
      UpdateSpaceException(phase: UpdateSpacePhase.download) =>
        'Free up disk space before downloading the update',
      UpdateSpaceException() =>
        'Free up disk space before installing the update',
      UpdateHttpException(statusCode: 429 || 503) =>
        'Update service busy. Try again later',
      UpdateHttpException(statusCode: 401 || 403) => 'Update access denied',
      TransferLimitException() => 'Download exceeds the transfer limit',
      TimeoutException() => 'Update timed out. Try again',
      _ => 'Update failed',
    });
  }

  String _progress(UpdateEvent event, String percentage, bool paused) {
    if (widget.progressLabel case final format?) return format(event);
    final local = MaterialLocalizations.of(context);
    String bytes(int count) {
      const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
      var unit = 0;
      while (count >= 1024 && unit < units.length - 1) {
        count ~/= 1024;
        unit++;
      }
      return '${local.formatDecimal(count)} ${units[unit]}';
    }

    return [
      percentage,
      '${bytes(event.received)} / ${bytes(event.total)}',
      if (!paused && event.bytesPerSecond > 0)
        '${bytes(event.bytesPerSecond)}/s',
    ].join(' · ');
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    final generation = _generation;
    setState(() => _busy = true);
    try {
      await action();
    } on RequestAbortedException {
      // User cancellation and pause are already reflected by the event stream.
    } on Object catch (error) {
      // Kit failures already have a persistent accessible status. Host
      // actions such as activation may throw without emitting an event.
      if (mounted &&
          generation == _generation &&
          !identical(widget.updater.kit.lastEvent?.error, error)) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(_failure(error))));
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final event = _last;
    final updater = widget.updater;
    final downloading =
        event?.phase == Phase.downloading || event?.phase == Phase.retrying;
    final offer = event?.update;
    final paused =
        (event?.error is DownloadPaused || event?.phase == Phase.available) &&
        updater.canResumeDownload;
    final percentage = event != null && event.total > 0
        ? '${MaterialLocalizations.of(context).formatDecimal(event.received * 100 ~/ event.total)}%'
        : null;
    final available =
        event?.phase == Phase.available &&
        offer != null &&
        identical(offer, updater.available);
    final ready =
        event?.phase == Phase.ready || (available && offer.installerReady);
    final stagedAot = ready && offer?.stagedAot == true;
    final notes =
        (offer ?? (downloading ? updater.available : null))?.release.notes ??
        '';
    final button = paused
        ? 'Resume download'
        : ready
        ? (offer?.kind == UpdateKind.installer
              ? 'Restart and install'
              : 'Apply update')
        : (available ? 'Download' : 'Check for updates');
    Future<void> action() async {
      if (widget.updater != updater || updater.kit.lastEvent != event) return;
      if (ready && offer?.kind == UpdateKind.installer) {
        await updater.quitAndInstall(expected: offer!.release);
      } else if (ready) {
        await widget.activate?.call();
      } else if (paused && updater.canResumeDownload ||
          available && identical(offer, updater.available)) {
        await updater.downloadUpdate();
      } else {
        await updater.checkForUpdates(
          manual: true,
          checkOnly: event?.error is TransferLimitException,
        );
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            [
              if (event?.version != null) event!.version!,
              if (event?.phase == Phase.failed && event?.error != null)
                _failure(event!.error!)
              else
                _label(
                  paused
                      ? 'Paused'
                      : ready
                      ? 'ready'
                      : event?.phase.name ?? 'idle',
                ),
            ].join(' · '),
          ),
        ),
        if (notes.isNotEmpty)
          Text(notes, maxLines: 6, overflow: TextOverflow.ellipsis),
        if ((downloading || paused) && percentage != null)
          Text(_progress(event!, percentage, paused)),
        if (stagedAot)
          Semantics(
            liveRegion: true,
            child: Text(_label('Code update ready for the next launch')),
          )
        else if (downloading) ...[
          ExcludeSemantics(
            excluding: percentage != null,
            child: LinearProgressIndicator(
              semanticsLabel: _label('Download progress'),
              semanticsValue: percentage,
              value: event!.total == 0 ? null : event.received / event.total,
            ),
          ),
          Wrap(
            children: [
              if (updater.canPauseDownload)
                TextButton(
                  onPressed: updater.pauseDownload,
                  child: Text(_label('Pause')),
                ),
              TextButton(
                onPressed: updater.cancel,
                child: Text(_label('Cancel')),
              ),
            ],
          ),
        ] else
          FilledButton(
            onPressed:
                _busy ||
                    _cooldown != null ||
                    event?.phase == Phase.checking ||
                    (ready &&
                        offer?.kind != UpdateKind.installer &&
                        widget.activate == null)
                ? null
                : () => unawaited(_run(action)),
            child: Text(_label(button)),
          ),
      ],
    );
  }
}
