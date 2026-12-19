// Native desktop controls for the local module and installer journal.
/// Offline recovery controls for signed updates.
library;

import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

/// The change presented to the host for approval.
enum RecoveryAction {
  /// Remove a staged installer or module before activation.
  discard,

  /// Withdraw the selected module at the next boot.
  rollback,
}

/// Localizable labels for [RecoveryPanel].
class RecoveryLabels {
  /// Labels for signed selections, plus the highest confirmed version.
  final String selected, bundled, previous, pending, installer, trial, floor;

  /// Shown only for local selections explicitly withdrawn by the publisher.
  final String withdrawn;

  /// Controls and feedback for an offline operation.
  final String discard, rollback, refresh, discarded, restart, failed, loading;

  /// English by default.
  const RecoveryLabels({
    this.selected = 'Selected module',
    this.bundled = 'Bundled app',
    this.previous = 'Previous module',
    this.pending = 'Staged module',
    this.installer = 'Staged installer',
    this.trial = 'Trial awaiting confirmation',
    this.withdrawn = 'Withdrawn by the publisher',
    this.floor = 'Highest confirmed version',
    this.discard = 'Discard staged update',
    this.rollback = 'Roll back on next launch',
    this.refresh = 'Refresh local status',
    this.discarded = 'Staged update discarded.',
    this.restart = 'The change takes effect on the next launch.',
    this.failed =
        'Could not verify or change the local selection. Refresh to try again.',
    this.loading = 'Checking local selection',
  });

  /// Brazilian Portuguese labels.
  static const ptBR = RecoveryLabels(
    selected: 'Módulo selecionado',
    bundled: 'Aplicativo original',
    previous: 'Módulo anterior',
    pending: 'Módulo baixado',
    installer: 'Instalador baixado',
    trial: 'Versão em teste aguardando confirmação',
    withdrawn: 'Retirada pelo publicador',
    floor: 'Maior versão confirmada',
    discard: 'Descartar atualização baixada',
    rollback: 'Reverter na próxima abertura',
    refresh: 'Atualizar estado local',
    discarded: 'Atualização descartada.',
    restart: 'A alteração será aplicada na próxima abertura.',
    failed: 'Não foi possível verificar ou alterar a seleção local. Atualize para tentar de novo.',
    loading: 'Verificando a seleção local',
  );
}

/// Displays local selections without polling, booting or starting a download.
/// The host should save work and obtain consent in [confirm]. No restart or
/// data migration occurs here. Trial confirmation belongs to the host.
class RecoveryPanel extends StatefulWidget {
  /// The same kit used for boot and downloads.
  final UpdateKit kit;

  /// Return true to approve the exact release shown, or omit for read-only use.
  final Future<bool> Function(RecoveryAction action, Release release)? confirm;

  /// Localized labels chosen by the host.
  final RecoveryLabels labels;

  /// Builds a recovery view that can be embedded in a scrolling settings page.
  const RecoveryPanel({
    super.key,
    required this.kit,
    this.confirm,
    this.labels = const RecoveryLabels(),
  });

  @override
  State<RecoveryPanel> createState() => _RecoveryPanelState();
}

class _RecoveryPanelState extends State<RecoveryPanel> {
  RecoverySnapshot? _snapshot;
  RecoveryAction? _result;
  bool _busy = false;
  bool _failed = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(RecoveryPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.kit != oldWidget.kit) _start();
  }

  void _start() {
    _generation++;
    _snapshot = null;
    _busy = false;
    unawaited(_run());
  }

  Future<void> _run([RecoveryAction? action, Release? release]) async {
    if (_busy) return;
    final generation = _generation;
    bool current() => mounted && generation == _generation;
    final kit = widget.kit;
    setState(() {
      _busy = true;
      _failed = false;
      _result = null;
    });
    try {
      if (action != null) {
        final confirm = widget.confirm;
        if (confirm == null || !await confirm(action, release!)) return;
        if (!current() || widget.confirm == null) return;
        switch (action) {
          case RecoveryAction.discard:
            await kit.discardStaged(release);
          case RecoveryAction.rollback:
            await kit.rollbackModule(release);
        }
        if (!current()) return;
        _result = action;
      }
      final snapshot = await kit.recoverySnapshot();
      if (current()) _snapshot = snapshot;
    } on Object {
      if (current()) {
        _snapshot = null;
        _failed = true;
      }
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = widget.labels;
    final status = _snapshot?.status;
    final revoked = _snapshot?.revoked ?? const <String>{};
    final staged = status?.pending ?? status?.installer;
    final target = staged ?? status?.active;
    final action = staged == null
        ? RecoveryAction.rollback
        : RecoveryAction.discard;
    Widget row(String label, String version) => Text('$label · $version');
    Widget selection(String label, Release release) {
      if (!revoked.contains(release.version)) {
        return row(label, release.version);
      }
      return Semantics(
        liveRegion: true,
        child: Text('$label · ${release.version} · ${labels.withdrawn}'),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (status != null) ...[
          if (status.active case final active?)
            selection(labels.selected, active)
          else
            row(labels.bundled, widget.kit.current),
          if (status.previous case final previous?)
            selection(labels.previous, previous),
          if (status.pending case final pending?)
            selection(labels.pending, pending),
          if (status.installer case final installer?)
            selection(labels.installer, installer),
          if (status.trial case final trial?) selection(labels.trial, trial),
          row(labels.floor, status.floor),
        ],
        if (_busy)
          LinearProgressIndicator(semanticsLabel: labels.loading)
        else ...[
          if (_result != null)
            Semantics(
              liveRegion: true,
              child: Text(
                _result == RecoveryAction.discard
                    ? labels.discarded
                    : labels.restart,
              ),
            ),
          if (_failed) Semantics(liveRegion: true, child: Text(labels.failed)),
        ],
        if (widget.confirm != null && target != null && status?.trial == null)
          OutlinedButton(
            onPressed: _busy ? null : () => unawaited(_run(action, target)),
            child: Text(staged == null ? labels.rollback : labels.discard),
          ),
        TextButton(
          onPressed: _busy ? null : () => unawaited(_run()),
          child: Text(labels.refresh),
        ),
      ],
    );
  }
}
