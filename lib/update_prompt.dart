/// Optional update prompt for store, desktop and web releases.
library;

import 'dart:async';

// Keep compatibility with hosts using the SDK Material widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'platform_updates.dart';
import 'src/platform_session.dart' show PromptSchedule;

/// Localizable labels for the optional prompt. Release notes are always
/// supplied by the signed feed or the store and remain plain text.
class UpdatePromptLabels {
  /// Optional localized title builder, including the version or Play code.
  final String Function(String version)? title;

  /// Message when the offer has no release notes.
  final String available;

  /// Formats an opt-in desktop preview. Both arguments are bytes.
  final String Function(int estimated, int full) downloadSize;

  /// In-progress message and accessible progress indicator name.
  final String inProgress;

  /// Labels for deferral, consent, restart and recovering a failed check.
  final String later, update, restart, retry;

  /// Download now and wait for a separate restart decision.
  final String download;

  /// Fresh approval for a desktop fallback that needs the full file.
  final String downloadFull;

  /// Disabled retry action while the update service requests a delay.
  final String waiting;

  /// Action to stop an application-owned desktop download.
  final String cancel;

  /// Desktop controls for a resumable transfer.
  final String pause, resume;

  /// Constructs a set of prompt strings. English labels are the default.
  const UpdatePromptLabels({
    this.title,
    this.available = 'A new version is available.',
    this.downloadSize = _englishSize,
    this.inProgress = 'Update in progress',
    this.later = 'Later',
    this.update = 'Update',
    this.download = 'Download update',
    this.downloadFull = 'Download full installer',
    this.restart = 'Restart',
    this.retry = 'Check again',
    this.waiting = 'Try again later',
    this.cancel = 'Cancel download',
    this.pause = 'Pause download',
    this.resume = 'Resume download',
  });

  /// Brazilian Portuguese labels.
  static const ptBR = UpdatePromptLabels(
    title: _portugueseTitle,
    available: 'Uma nova versão está disponível.',
    downloadSize: _portugueseSize,
    inProgress: 'Atualização em andamento',
    later: 'Mais tarde',
    update: 'Atualizar',
    download: 'Baixar atualização',
    downloadFull: 'Baixar instalador completo',
    restart: 'Reiniciar',
    retry: 'Verificar novamente',
    waiting: 'Tente novamente mais tarde',
    cancel: 'Cancelar download',
    pause: 'Pausar download',
    resume: 'Retomar download',
  );
  static String _size(int bytes, {bool portuguese = false}) {
    if (bytes < 1024) return '$bytes B';
    final mb = bytes >= 1024 * 1024;
    final divisor = mb ? 1024 * 1024 : 1024;
    final decimal = (bytes / divisor).toStringAsFixed(1);
    final value = decimal.endsWith('.0') ? decimal.split('.').first : decimal;
    return '${portuguese ? value.replaceFirst('.', ',') : value} ${mb ? 'MiB' : 'KiB'}';
  }

  static String _englishSize(int estimated, int full) {
    final text = 'Estimated download of ${_size(estimated)}.';
    return estimated == full
        ? text
        : '$text Full installer size is ${_size(full)}.';
  }

  static String _portugueseSize(int estimated, int full) {
    final text = 'Download estimado de ${_size(estimated, portuguese: true)}.';
    return estimated == full
        ? text
        : '$text O instalador completo tem ${_size(full, portuguese: true)}.';
  }

  static String _portugueseTitle(String version) => 'Atualização $version';
}

/// Checks on mount and resume. Keeps the host mounted while a required
/// offer is visible. Place inside a MaterialApp, above the relevant page.
class UpdatePrompt extends StatefulWidget {
  /// Session owned by the application.
  final PlatformUpdates updates;

  /// Application subtree shown while no prompt is needed.
  final Widget child;

  /// Strings chosen by the host for the current application locale.
  final UpdatePromptLabels labels;

  /// Optional delay after each operation before another foreground check.
  /// Null disables periodic checks. Mount, resume, store events and
  /// a pending signed desktop deadline can still trigger a refresh.
  final Duration? checkInterval;

  /// Wait until the first frame before starting the initial check.
  final bool deferFirstCheck;

  /// Local host policy that can require an eligible update.
  final bool Function(PlatformOffer)? require;

  /// Receives check, handoff and progress stream errors. Keep adapter
  /// details private and show localized messages to the user.
  final void Function(Object)? onError;

  /// On supported desktops, stage first and request separate approval to
  /// restart. The save hook runs on the restart action only.
  final bool separateDownload;

  /// Graceful save hook before a store handoff or browser reload.
  final Future<bool> Function()? beforeApply;

  /// Creates an automatic update gate without taking ownership of the session.
  const UpdatePrompt({
    super.key,
    required this.updates,
    required this.child,
    this.require,
    this.checkInterval,
    this.onError,
    this.beforeApply,
    this.deferFirstCheck = false,
    this.separateDownload = false,
    this.labels = const UpdatePromptLabels(),
  });
  @override
  State<UpdatePrompt> createState() => _PromptState();
}

class _PromptState extends State<UpdatePrompt> with WidgetsBindingObserver {
  StreamSubscription<StoreProgress>? _sub;
  PlatformOffer? _offer;
  bool _busy = false;
  bool _refresh = false;
  (String, String?, bool)? _dismissed;
  bool _retry = false;
  double? _fraction;
  int _generation = 0;
  Timer? _retryDelay;
  DateTime? _checkStarted;
  bool _foreground = true;
  bool _waitingForFrame = false;
  bool _deferred = false;

  void _validateInterval() {
    final interval = widget.checkInterval;
    if (interval != null && interval.inMilliseconds < 1) {
      throw ArgumentError.value(
        interval,
        'checkInterval',
        'Expected at least 1 ms',
      );
    }
  }

  // Re-enable the retry action without making a request. Recurring checks
  // follow their own schedule even when the service extends a cooldown.
  void _updateRetryDelay() {
    _retryDelay?.cancel();
    _retryDelay = null;
    if (!_foreground || !_retry || _offer == null) return;
    final wait = widget.updates.nextCheckDelay();
    if (wait <= Duration.zero) return;
    _retryDelay = Timer(wait, () {
      if (mounted) setState(_updateRetryDelay);
    });
  }

  void _schedule() {
    widget.updates.cancelPromptTimer();
    if (!_foreground || _busy) return;
    var interval = widget.checkInterval;
    final offer = _offer;
    final deadline = offer?.mandatory == false ? offer?.mandatoryAfter : null;
    final checked = _checkStarted;
    // Revalidate once at the deadline. A withdrawn offer must not become
    // blocking on a timer alone. A failed refresh must not cause a loop.
    if (deadline != null && checked != null && checked.isBefore(deadline)) {
      final remaining = deadline.difference(DateTime.now());
      const minimum = Duration(milliseconds: 1);
      final delay = remaining < minimum ? minimum : remaining;
      if (interval == null || delay < interval) interval = delay;
    }
    if (interval == null) return;
    widget.updates.schedulePromptCheck(interval, () {
      if (!mounted || !_foreground) return;
      // A manual operation may have received a new deadline since scheduling.
      if (widget.updates.nextCheckDelay() > Duration.zero) {
        _schedule();
      } else {
        unawaited(_check());
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _validateInterval();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _bind();
  }

  @override
  void didUpdateWidget(UpdatePrompt oldWidget) {
    super.didUpdateWidget(oldWidget);
    _validateInterval();
    if (oldWidget.updates != widget.updates) {
      oldWidget.updates.detachPrompt();
      _bind();
    } else if (oldWidget.checkInterval != widget.checkInterval) {
      if (_deferred) {
        _start();
      } else {
        _schedule();
      }
    }
  }

  void _start() {
    if (!_foreground || _waitingForFrame) return;
    _deferred = widget.updates.deferPromptStartup(widget.checkInterval, _start);
    if (!_deferred) unawaited(_check());
  }

  void _bind() {
    widget.updates.attachPrompt();
    _retryDelay?.cancel();
    _retryDelay = null;
    _generation++;
    _deferred = false;
    _checkStarted = null;
    unawaited(_sub?.cancel());
    _offer = null;
    _dismissed = null;
    _retry = false;
    _fraction = null;
    _busy = false;
    _refresh = false;
    final generation = _generation;
    _sub = widget.updates.progress.listen(
      (event) {
        if (mounted && generation == _generation) _onProgress(event);
      },
      onError: (Object error) {
        if (!mounted || generation != _generation) return;
        if (_offer != null) {
          setState(() {
            _fraction = null;
            _retry = true;
            _updateRetryDelay();
          });
        }
        widget.onError?.call(error);
      },
    );
    _waitingForFrame = widget.deferFirstCheck;
    if (!_waitingForFrame) {
      _start();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _generation) return;
      _waitingForFrame = false;
      _start();
    });
  }

  void _onProgress(StoreProgress event) {
    if (event.phase == 'downloading') {
      final value = event.total <= 0
          ? null
          : (event.bytes / event.total).clamp(0.0, 1.0);
      if (_fraction != value &&
          (_offer?.phase == 'downloading' ||
              widget.updates.canCancelDownload)) {
        setState(() => _fraction = value);
      }
      return;
    }
    if (event.phase == 'staged') {
      setState(() => _fraction = null);
      return;
    }
    if (event.phase == 'installed' ||
        event.phase == 'ready' ||
        event.phase == 'failed' ||
        event.phase == 'cancelled') {
      if (event.phase != 'ready') _dismissed = null;
      unawaited(_check());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    widget.updates.cancelPromptTimer();
    _updateRetryDelay();
    if (_foreground) _start();
  }

  bool _required(PlatformOffer value) =>
      value.mandatory || value.resume || (widget.require?.call(value) ?? false);
  Future<void> _check() async {
    widget.updates.cancelPromptTimer();
    if (!mounted || !_foreground || _waitingForFrame) return;
    _deferred = false;
    if (_busy) {
      _refresh = true;
      return;
    }
    if (_retry && widget.updates.nextCheckDelay() > Duration.zero) {
      setState(_updateRetryDelay);
      _schedule();
      return;
    }
    final generation = _generation;
    setState(() => _busy = true);
    try {
      _checkStarted = DateTime.now();
      final offer = await widget.updates.check();
      if (!mounted || generation != _generation) return;
      setState(() {
        if (offer?.version != _offer?.version ||
            offer?.phase != 'downloading' ||
            offer?.downloadFraction != null) {
          _fraction = offer?.downloadFraction;
        }
        _offer = offer;
        _retry = false;
      });
    } on Object catch (e) {
      if (mounted && generation == _generation) {
        widget.onError?.call(e);
        if (_offer != null) setState(() => _retry = true);
      }
    } finally {
      _finish(generation);
    }
  }

  void _finish(int generation) {
    if (!mounted || generation != _generation) return;
    setState(() {
      _busy = false;
      _updateRetryDelay();
    });
    if (_refresh) {
      _refresh = false;
      unawaited(_check());
    } else {
      _schedule();
    }
  }

  bool _stage(PlatformOffer offer) =>
      widget.separateDownload &&
      widget.updates.supportsStaging &&
      offer.phase != 'ready';

  Future<void> _apply(PlatformOffer offer) async {
    if (_busy || !_foreground) return;
    widget.updates.cancelPromptTimer();
    final generation = _generation;
    setState(() => _busy = true);
    try {
      if (_retry) {
        _refresh = true;
        return;
      }
      final stageOnly = _stage(offer);
      if ((!stageOnly && !(await widget.beforeApply?.call() ?? true)) ||
          !mounted ||
          generation != _generation) {
        return;
      }
      // Saving can outlive the foreground session. Recheck on resume and
      // wait for fresh consent before opening a store or restarting the app.
      if (!_foreground || _retry || stageOnly != _stage(offer)) return;
      if (_refresh || !identical(widget.updates.available, offer)) {
        _refresh = true;
        return;
      }
      final applying = stageOnly
          ? widget.updates.stage(expected: offer)
          : widget.updates.apply(
              expected: offer,
              immediate: _required(offer) && offer.immediate,
            );
      if (widget.updates.canCancelDownload) setState(() => _fraction = null);
      final accepted = await applying;
      if (!mounted || generation != _generation) return;
      if (!accepted && offer.estimatedDownloadBytes != null) {
        // A pause, cancellation or save veto can change the remaining cost.
        _refresh = true;
      }
      if (accepted) {
        if (stageOnly || _required(offer)) {
          _refresh = true;
        } else {
          setState(() => _offer = null);
        }
      }
    } on Object catch (e) {
      if (mounted && generation == _generation) {
        widget.onError?.call(e);
        setState(() => _retry = true);
      }
    } finally {
      _finish(generation);
    }
  }

  @override
  void dispose() {
    widget.updates.detachPrompt();
    _retryDelay?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final labels = widget.labels;
    final offer = _offer;
    final required = offer != null && _required(offer);
    final identity = offer == null
        ? null
        : (offer.version, offer.build, offer.phase == 'ready');
    final visible = offer != null && (required || _dismissed != identity);
    final label = offer?.build == null || offer?.build == offer?.version
        ? offer?.version ?? ''
        : '${offer!.version} (${offer.build})';
    final cancellable = widget.updates.canCancelDownload;
    final pending =
        cancellable ||
        (offer?.phase == 'downloading' && offer?.resume != true) ||
        offer?.phase == 'installing';
    final value = cancellable || offer?.phase == 'downloading'
        ? _fraction
        : null;
    final percentage = value == null
        ? null
        : '${MaterialLocalizations.of(context).formatDecimal((100 * value).floor())}%';
    final canDefer = visible && !required && !_busy;
    void defer() {
      if (canDefer && !_busy && mounted && identical(_offer, offer)) {
        setState(() => _dismissed = identity);
      }
    }

    return PopScope<Object?>(
      canPop: !visible,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) defer();
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            excluding: visible,
            child: ExcludeFocus(excluding: visible, child: widget.child),
          ),
          if (visible) ...[
            ModalBarrier(
              dismissible: canDefer,
              color: Colors.black54,
              semanticsLabel: canDefer ? labels.later : null,
              onDismiss: defer,
            ),
            FocusScope(
              autofocus: true,
              onKeyEvent: (_, event) {
                if (event.logicalKey != LogicalKeyboardKey.escape) {
                  return KeyEventResult.ignored;
                }
                if (event is KeyDownEvent) defer();
                return KeyEventResult.handled;
              },
              child: Center(
                child: AlertDialog(
                  scrollable: true,
                  title: Text(labels.title?.call(label) ?? 'Update $label'),
                  content: pending && !_retry
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ExcludeSemantics(child: Text(labels.inProgress)),
                            LinearProgressIndicator(
                              semanticsLabel: labels.inProgress,
                              semanticsValue: percentage,
                              value: value,
                            ),
                            if (percentage != null)
                              ExcludeSemantics(child: Text(percentage)),
                          ],
                        )
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              offer.notes.isEmpty
                                  ? labels.available
                                  : offer.notes,
                            ),
                            if (!_retry && offer.estimatedDownloadBytes != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                  labels.downloadSize(
                                    offer.estimatedDownloadBytes!,
                                    offer.totalBytes,
                                  ),
                                ),
                              ),
                          ],
                        ),
                  actions: [
                    if (widget.updates.canPauseDownload)
                      TextButton(
                        onPressed: () {
                          if (widget.updates.pauseDownload()) {
                            setState(() => _fraction = null);
                          }
                        },
                        child: Text(labels.pause),
                      ),
                    if (cancellable)
                      TextButton(
                        onPressed: () {
                          if (widget.updates.cancelDownload()) {
                            setState(() => _fraction = null);
                          }
                        },
                        child: Text(labels.cancel),
                      )
                    else if (!required)
                      TextButton(
                        onPressed: canDefer ? defer : null,
                        child: Text(labels.later),
                      ),
                    FilledButton(
                      onPressed:
                          _busy || _retryDelay != null || (pending && !_retry)
                          ? null
                          : () => _apply(offer),
                      child: Text(
                        _retryDelay != null
                            ? labels.waiting
                            : _retry
                            ? labels.retry
                            : widget.updates.canResumeDownload
                            ? labels.resume
                            : offer.requiresFullDownload
                            ? labels.downloadFull
                            : _stage(offer)
                            ? labels.download
                            : offer.phase == 'ready'
                            ? labels.restart
                            : labels.update,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
