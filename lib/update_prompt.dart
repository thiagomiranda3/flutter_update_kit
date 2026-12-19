/// Optional update prompt for store, desktop and web releases.
library;

import 'dart:async';

// Keep compatibility with hosts using the SDK Material widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'platform_updates.dart';

/// Checks on mount and resume. Keeps the host mounted while a required
/// offer is visible. Place inside a MaterialApp, above the relevant page.
class UpdatePrompt extends StatefulWidget {
  /// Session owned by the application.
  final PlatformUpdates updates;

  /// Application subtree shown while no prompt is needed.
  final Widget child;

  /// Local host policy that can require an eligible update.
  final bool Function(PlatformOffer)? require;

  /// Receives connection errors without replacing the application's UI.
  final void Function(Object)? onError;

  /// Graceful save hook before a store handoff or browser reload.
  final Future<bool> Function()? beforeApply;

  /// Creates an automatic update gate without taking ownership of the session.
  const UpdatePrompt({
    super.key,
    required this.updates,
    required this.child,
    this.require,
    this.onError,
    this.beforeApply,
  });
  @override
  State<UpdatePrompt> createState() => _PromptState();
}

class _PromptState extends State<UpdatePrompt> with WidgetsBindingObserver {
  StreamSubscription<StoreProgress>? _sub;
  PlatformOffer? _offer;
  bool _busy = false;
  bool _refresh = false;
  String? _dismissed;
  String? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bind();
  }

  @override
  void didUpdateWidget(UpdatePrompt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.updates != widget.updates) _bind();
  }

  void _bind() {
    _generation++;
    unawaited(_sub?.cancel());
    _offer = null;
    _dismissed = null;
    _error = null;
    _busy = false;
    _refresh = false;
    _sub = widget.updates.progress.listen((event) {
      if (event.phase == 'ready' ||
          event.phase == 'failed' ||
          event.phase == 'cancelled') {
        _dismissed = null;
        unawaited(_check());
      }
    });
    unawaited(_check());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_check());
  }

  bool _required(PlatformOffer value) =>
      value.mandatory || value.resume || (widget.require?.call(value) ?? false);
  Future<void> _check() async {
    if (_busy) {
      _refresh = true;
      return;
    }
    final generation = _generation;
    _busy = true;
    try {
      final offer = await widget.updates.check();
      if (!mounted || generation != _generation) return;
      setState(() {
        _offer = offer;
        _error = null;
      });
    } on Object catch (e) {
      if (mounted && generation == _generation) {
        widget.onError?.call(e);
        if (_offer != null) setState(() => _error = 'Check again');
      }
    } finally {
      _finish(generation);
    }
  }

  void _finish(int generation) {
    if (!mounted || generation != _generation) return;
    setState(() => _busy = false);
    if (_refresh) {
      _refresh = false;
      unawaited(_check());
    }
  }

  Future<void> _apply(PlatformOffer offer) async {
    final generation = _generation;
    setState(() => _busy = true);
    try {
      if (_error != null) {
        _refresh = true;
        return;
      }
      if (!(await widget.beforeApply?.call() ?? true) ||
          !mounted ||
          generation != _generation) {
        return;
      }
      if (_refresh || !identical(widget.updates.available, offer)) {
        _refresh = true;
        return;
      }
      final accepted = await widget.updates.apply(
        expected: offer,
        immediate: _required(offer) && offer.immediate,
      );
      if (!mounted || generation != _generation) return;
      if (accepted) {
        if (_required(offer)) {
          _refresh = true;
        } else {
          setState(() => _offer = null);
        }
      }
    } on Object catch (e) {
      if (mounted && generation == _generation) {
        widget.onError?.call(e);
        setState(() => _error = 'Check again');
      }
    } finally {
      _finish(generation);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final offer = _offer;
    final required = offer != null && _required(offer);
    final visible = offer != null && (required || _dismissed != offer.version);
    final pending =
        offer?.phase == 'downloading' || offer?.phase == 'installing';
    return PopScope(
      canPop: !required,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ExcludeFocus(excluding: visible && required, child: widget.child),
          if (visible) ...[
            ModalBarrier(
              dismissible: !required && !_busy,
              color: Colors.black54,
              onDismiss: () => setState(() => _dismissed = offer.version),
            ),
            Center(
              child: AlertDialog(
                scrollable: true,
                title: Text('Update ${offer.version}'),
                content: Text(
                  pending
                      ? 'Update in progress'
                      : offer.notes.isEmpty
                      ? 'A new version is available.'
                      : offer.notes,
                ),
                actions: [
                  if (!required)
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() => _dismissed = offer.version),
                      child: const Text('Later'),
                    ),
                  FilledButton(
                    onPressed: _busy || (pending && _error == null)
                        ? null
                        : () => _apply(offer),
                    child: Text(
                      _error ?? (offer.phase == 'ready' ? 'Restart' : 'Update'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
