// Exercise the independent recovery view without opening actual applications.
import 'dart:async';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:flutter_update_kit/widgets.dart';

const _broken = (
  base: SlotIntegrity.invalid,
  candidate: SlotIntegrity.missing,
  selected: JournalSelection.unreadable,
  interruptedTrial: null,
  candidateRejected: null,
);

const _recovered = (
  base: SlotIntegrity.verified,
  candidate: SlotIntegrity.unavailable,
  selected: JournalSelection.base,
  interruptedTrial: true,
  candidateRejected: true,
);

class _Probe extends BundleSupervisor {
  InstallationReport report = _broken;
  int repairs = 0;
  @override
  Future<Directory?> restoreSelectedInstallation(
    BundleSlot base,
    BundleSlot candidate, {
    required InstallationReport expected,
    required Directory replacement,
  }) async {
    if (expected != report) throw StateError('stale');
    repairs++;
    report = _recovered;
    return null;
  }

  int checks = 0;
  bool unavailable = false;
  Completer<void>? waiting;

  _Probe()
    : super(
        app: 'demo',
        entry: 'app',
        journal: File('unused'),
        key: SimplePublicKey(List.filled(32, 0), type: KeyPairType.ed25519),
      );

  @override
  Future<InstallationReport> inspectInstallations(
    BundleSlot base,
    BundleSlot candidate,
  ) async {
    checks++;
    await waiting?.future;
    if (unavailable) throw StateError('private journal path');
    return report;
  }
}

void main() {
  final base = BundleSlot(Directory('a'), '1.0.0', 'private token');
  final next = BundleSlot(Directory('b'), '1.1.0', 'private token');
  Widget page(
    _Probe host, {
    Future<void> Function(InstallationReport)? repair,
    Directory? replacement,
    LauncherRecoveryLabels labels = const LauncherRecoveryLabels(),
  }) => MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: LauncherRecoveryPanel(
          supervisor: host,
          base: base,
          candidate: next,
          labels: labels,
          onRepair: repair,
          replacement: replacement,
        ),
      ),
    ),
  );

  testWidgets('show a read-only report, hide private errors and retry', (
    tester,
  ) async {
    final host = _Probe()..unavailable = true;
    await tester.pumpWidget(page(host));
    await tester.pumpAndSettle();
    expect(find.textContaining('Close the app'), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    host.unavailable = false;
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(
      find.text('Base installation · 1.0.0 · Verification failed'),
      findsOneWidget,
    );
    expect(find.text('Update · 1.1.0 · Missing'), findsOneWidget);
    expect(find.text('Could not read the saved selection.'), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    expect(find.text('View repair options'), findsNothing);
  });

  testWidgets(
    'a changed report requires a new tap and repair completion refreshes both slots',
    (tester) async {
      final host = _Probe();
      final seen = <InstallationReport>[];
      const labels = LauncherRecoveryLabels.ptBR;
      final done = Completer<void>();
      await tester.pumpWidget(
        page(
          host,
          labels: labels,
          repair: (report) async {
            seen.add(report);
            await done.future;
          },
        ),
      );
      await tester.pumpAndSettle();
      host.report = _recovered;
      await tester.tap(find.text(labels.repair));
      await tester.pumpAndSettle();
      expect(seen, isEmpty);
      expect(find.text(labels.changed), findsOneWidget);
      expect(find.text(labels.interrupted), findsOneWidget);
      expect(find.text(labels.rejected), findsOneWidget);
      await tester.tap(find.text(labels.repair));
      await tester.pump();
      expect(seen, [_recovered]);
      expect(
        tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
        isNull,
      );
      expect(
        tester.widget<TextButton>(find.byType(TextButton)).onPressed,
        isNull,
      );
      host.report = _broken;
      done.complete();
      await tester.pumpAndSettle();
      expect(host.checks, 4);
      expect(find.text(labels.unreadable), findsOneWidget);
      expect(find.text(labels.changed), findsNothing);
    },
  );

  testWidgets('replacing the launcher invalidates pending repair requests', (
    tester,
  ) async {
    final old = _Probe();
    final replacement = _Probe()..report = _recovered;
    var calls = 0;
    Future<void> repair(InstallationReport report) async {
      calls++;
    }

    await tester.pumpWidget(page(old, repair: repair));
    await tester.pumpAndSettle();
    final blocked = old.waiting = Completer<void>();
    await tester.tap(find.text('View repair options'));
    await tester.pump();
    await tester.pumpWidget(page(replacement, repair: repair));
    blocked.complete();
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.text('The base installation is selected.'), findsOneWidget);
    expect(find.textContaining('Could not read'), findsNothing);
  });

  testWidgets('repair requires explicit approval and a known selection', (
    tester,
  ) async {
    final host = _Probe();
    final dir = Directory('prepared');
    await tester.pumpWidget(page(host, replacement: dir));
    await tester.pumpAndSettle();
    expect(find.text('Restore installation'), findsNothing);
    host.report = (
      base: SlotIntegrity.invalid,
      candidate: SlotIntegrity.missing,
      selected: JournalSelection.base,
      interruptedTrial: false,
      candidateRejected: false,
    );
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    for (final accept in [false, true]) {
      await tester.tap(find.text('Restore installation'));
      // The launcher progress indicator animates while awaiting consent.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Restore installation · 1.0.0'), findsOneWidget);
      expect(host.repairs, 0);
      await tester.tap(
        accept ? find.byType(FilledButton) : find.text('Cancel'),
      );
      await tester.pumpAndSettle();
    }
    expect(host.repairs, 1);
    expect(find.text('Restore installation'), findsNothing);
  });
}
