// Display trusted launcher diagnostics outside the two installations.
// The launcher owns any user-approved repair and subsequent launch.
import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_update_kit/supervisor.dart';

/// Localized status messages for [LauncherRecoveryPanel].
class LauncherRecoveryLabels {
  /// Installation roles.
  final String base, candidate;

  /// Labels for the integrity of each installation.
  final String verified, missing, invalid, unavailable;

  /// Descriptions of the saved launcher selection.
  final String initial, selectedBase, selectedCandidate, other, unreadable;

  /// An interrupted trial and a persisted rejection can occur independently.
  final String interrupted, rejected;

  /// Actions and progress messages.
  final String inspect, checking, repair, changed, failed;

  /// English by default.
  const LauncherRecoveryLabels({
    this.base = 'Base installation',
    this.candidate = 'Update',
    this.verified = 'Verified',
    this.missing = 'Missing',
    this.invalid = 'Verification failed',
    this.unavailable = 'Could not check',
    this.initial = 'No saved selection yet.',
    this.selectedBase = 'The base installation is selected.',
    this.selectedCandidate = 'The update is selected.',
    this.other = 'The saved selection refers to a different installation.',
    this.unreadable = 'Could not read the saved selection.',
    this.interrupted = 'The previous trial was interrupted.',
    this.rejected = 'The launcher previously rejected this update.',
    this.inspect = 'Check again',
    this.checking = 'Checking installations',
    this.repair = 'View repair options',
    this.changed = 'The status changed. Review it before continuing.',
    this.failed = 'Close the app and try checking the installations again.',
  });

  /// Brazilian Portuguese labels.
  static const ptBR = LauncherRecoveryLabels(
    base: 'Instalação original',
    candidate: 'Atualização',
    verified: 'Verificada',
    missing: 'Ausente',
    invalid: 'Falha na verificação',
    unavailable: 'Não foi possível verificar',
    initial: 'Nenhuma versão selecionada até agora.',
    selectedBase: 'A instalação original está selecionada.',
    selectedCandidate: 'A atualização está selecionada.',
    other: 'A seleção salva aponta para outra instalação.',
    unreadable: 'Não foi possível ler a seleção salva.',
    interrupted: 'O teste da versão anterior foi interrompido.',
    rejected: 'O inicializador já rejeitou esta atualização.',
    inspect: 'Verificar novamente',
    checking: 'Verificando instalações',
    repair: 'Ver opções de reparo',
    changed: 'O estado mudou. Confira as informações antes de continuar.',
    failed: 'Feche o aplicativo e tente verificar as instalações novamente.',
  );

  String _integrity(SlotIntegrity status) => switch (status) {
    SlotIntegrity.verified => verified,
    SlotIntegrity.missing => missing,
    SlotIntegrity.invalid => invalid,
    SlotIntegrity.unavailable => unavailable,
  };

  String _selection(JournalSelection status) => switch (status) {
    JournalSelection.initial => initial,
    JournalSelection.base => selectedBase,
    JournalSelection.candidate => selectedCandidate,
    JournalSelection.other => other,
    JournalSelection.unreadable => unreadable,
  };
}

/// A recovery view for an independent Flutter launcher, outside both slots.
/// Place in a scrollable Material surface after a failed launch. This view
/// never starts an app, downloads a replacement or modifies a profile.
class LauncherRecoveryPanel extends StatefulWidget {
  /// Launcher configured with the same key, state and platform checks.
  final BundleSupervisor supervisor;

  /// Trusted local descriptors. Keep them stable across rebuilds.
  final BundleSlot base, candidate;

  /// Optional host UI for repair options. The panel checks both slots
  /// again before opening it. Ask for confirmation and revalidate inside
  /// the host before making changes. Return when the UI closes.
  final Future<void> Function(InstallationReport report)? onRepair;

  /// Localized status and action labels.
  final LauncherRecoveryLabels labels;

  /// Creates a read-only view unless [onRepair] is supplied.
  const LauncherRecoveryPanel({
    super.key,
    required this.supervisor,
    required this.base,
    required this.candidate,
    this.onRepair,
    this.labels = const LauncherRecoveryLabels(),
  });

  @override
  State<LauncherRecoveryPanel> createState() => _LauncherRecoveryState();
}

class _LauncherRecoveryState extends State<LauncherRecoveryPanel> {
  InstallationReport? _report;
  bool _busy = false;
  bool _changed = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  @override
  void didUpdateWidget(LauncherRecoveryPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.supervisor != oldWidget.supervisor ||
        widget.base != oldWidget.base ||
        widget.candidate != oldWidget.candidate) {
      _generation++;
      _report = null;
      _busy = false;
      unawaited(_check());
    }
  }

  Future<void> _check({bool repair = false}) async {
    if (_busy) return;
    final generation = _generation;
    bool current() => mounted && _generation == generation;
    final host = widget;
    Future<InstallationReport> inspect() =>
        host.supervisor.inspectInstallations(host.base, host.candidate);
    setState(() {
      _busy = true;
      _changed = false;
    });
    try {
      final report = await inspect();
      if (!current()) return;
      if (!repair || _report != report) {
        _report = report;
        _changed = repair;
        return;
      }
      final open = host.onRepair;
      if (open == null || widget.onRepair != open) return;
      await open(report);
      if (!current()) return;
      final refreshed = await inspect();
      if (current()) _report = refreshed;
    } on Object {
      // Native errors can contain private paths and credentials.
      if (current()) _report = null;
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = widget.labels;
    final report = _report;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (report != null) ...[
          Text(
            '${labels.base} · ${widget.base.version} · ${labels._integrity(report.base)}',
          ),
          Text(
            '${labels.candidate} · ${widget.candidate.version} · ${labels._integrity(report.candidate)}',
          ),
          Text(labels._selection(report.selected)),
          if (report.interruptedTrial == true) Text(labels.interrupted),
          if (report.candidateRejected == true) Text(labels.rejected),
        ],
        if (_busy)
          LinearProgressIndicator(semanticsLabel: labels.checking)
        else if (report == null || _changed)
          Semantics(
            liveRegion: true,
            child: Text(_changed ? labels.changed : labels.failed),
          ),
        Wrap(
          children: [
            if (widget.onRepair != null && report != null)
              OutlinedButton(
                onPressed: _busy ? null : () => unawaited(_check(repair: true)),
                child: Text(labels.repair),
              ),
            TextButton(
              onPressed: _busy ? null : () => unawaited(_check()),
              child: Text(labels.inspect),
            ),
          ],
        ),
      ],
    );
  }
}
