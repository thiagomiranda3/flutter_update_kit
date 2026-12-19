// Exercise the settings controls with real signed descriptors on local disk.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/diagnostics.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Host {
  final Directory root;
  final SimpleKeyPair key;
  late final UpdateKit kit;
  final server = <String, List<int>>{};
  int requests = 0;

  _Host(this.root, this.key);

  static Future<_Host> create({http.Client? client, int? free}) async {
    final host = _Host(
      await Directory.systemTemp.createTemp('panel-'),
      await Ed25519().newKeyPair(),
    );
    host.kit = UpdateKit(
      app: 'demo',
      channel: 'stable',
      target: 'linux-x64',
      current: '1.0.0',
      abi: 'test',
      cohort: 0,
      freeBytes: free == null ? null : (_) async => free,
      feed: Uri.https('example.invalid', '/index.json'),
      storage: host.root,
      publicKey: base64Encode((await host.key.extractPublicKey()).bytes),
      client:
          client ??
          MockClient((req) async {
            host.requests++;
            return http.Response.bytes(
              host.server[req.url.pathSegments.last]!,
              200,
            );
          }),
    );
    addTearDown(() async {
      host.kit.dispose();
      await host.root.delete(recursive: true);
    });
    return host;
  }

  Future<void> stage(
    String version, {
    bool installer = false,
    String notes = '',
    bool download = true,
  }) async {
    final bytes = utf8.encode(version);
    final name = installer ? 'demo.deb' : 'main.evc';
    server[name] = bytes;
    final asset = Artifact(
      name,
      bytes.length,
      sha256.convert(bytes).toString(),
    );
    final release = Release(
      app: kit.app,
      channel: kit.channel,
      version: version,
      target: kit.target,
      abi: kit.abi,
      notes: notes,
      installer: installer ? asset : null,
      module: installer ? null : asset,
    );
    server['index.json'] = utf8.encode(await release.sign(key));
    if (download) await kit.download((await kit.check())!);
  }
}

Widget _page(
  _Host host, [
  Future<bool> Function(RecoveryAction, Release)? confirm,
]) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: RecoveryPanel(
        kit: host.kit,
        confirm: confirm,
        labels: RecoveryLabels.ptBR,
      ),
    ),
  ),
);

// Wait for real filesystem operations while advancing the widget clock.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 1000; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (find.byType(LinearProgressIndicator).evaluate().isEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  fail('Local journal did not settle');
}

void main() {
  const labels = RecoveryLabels.ptBR;
  testWidgets(
    'a limit failure refreshes metadata before offering manual transfer',
    (tester) async {
      final host = (await tester.runAsync(_Host.create))!;
      final diagnostics = UpdateDiagnostics(host.kit);
      addTearDown(diagnostics.close);
      final updater = AutoUpdater(
        host.kit,
        prepareToQuit: () async => false,
        quit: () async {},
      );
      await tester.runAsync(() async {
        await host.stage('1.2.0', installer: true, download: false);
        await updater.checkForUpdates(checkOnly: true);
        await expectLater(
          updater.downloadUpdate(maxTransferBytes: 4),
          throwsA(isA<TransferLimitException>()),
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UpdatePanel(updater: updater)),
        ),
      );
      expect(find.text('Download exceeds the transfer limit'), findsOneWidget);
      final event = diagnostics.snapshot().last;
      expect(event['transferLimit'], 4);
      expect(event['committedBytes'], 0);
      expect(event['requestedBytes'], 5);
      expect(diagnostics.exportJson(), isNot(contains(host.root.path)));
      expect(host.requests, 1);
      await tester.tap(find.text('Check for updates'));
      for (
        var i = 0;
        i < 200 && find.text('Download').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.text('Download'), findsOneWidget);
      expect(host.requests, 2);
      expect(host.kit.lastEvent?.phase, Phase.available);
    },
  );

  testWidgets(
    'disk shortage reports a translatable action and safe byte counts',
    (tester) async {
      final host = (await tester.runAsync(() => _Host.create(free: 1)))!;
      final updater = AutoUpdater(
        host.kit,
        autoDownload: false,
        prepareToQuit: () async => false,
        quit: () async {},
      );
      await tester.runAsync(() async {
        await host.stage('1.2.0', installer: true, download: false);
        await updater.checkForUpdates();
        await expectLater(
          updater.downloadUpdate(),
          throwsA(isA<UpdateSpaceException>()),
        );
      });
      Widget page({String Function(Object)? format}) => MaterialApp(
        home: Scaffold(
          body: UpdatePanel(
            updater: updater,
            translate: (key) =>
                key.startsWith('Free up disk space') ? 'Libere espaço' : key,
            failureLabel: format,
          ),
        ),
      );
      await tester.pumpWidget(page());
      expect(find.text('Libere espaço'), findsOneWidget);
      expect(find.textContaining(host.root.path), findsNothing);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull,
      );
      await tester.pumpWidget(
        page(
          format: (error) {
            final space = error as UpdateSpaceException;
            return 'Disponível ${space.availableBytes} B';
          },
        ),
      );
      expect(find.text('Disponível 1 B'), findsOneWidget);
    },
  );

  testWidgets(
    'rate limit disables check without exposing the feed or retrying on its own',
    (tester) async {
      var calls = 0;
      final host = (await tester.runAsync(
        () => _Host.create(
          client: MockClient((_) async {
            calls++;
            return http.Response(
              'private response',
              429,
              headers: {'retry-after': '120'},
            );
          }),
        ),
      ))!;
      final updater = AutoUpdater(
        host.kit,
        prepareToQuit: () async => false,
        quit: () async {},
      );
      await tester.runAsync(() async {
        await expectLater(
          updater.checkForUpdates(),
          throwsA(isA<UpdateHttpException>()),
        );
      });
      final before = calls;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UpdatePanel(updater: updater)),
        ),
      );
      expect(find.text('Update service busy. Try again later'), findsOneWidget);
      expect(find.textContaining('example.invalid'), findsNothing);
      expect(find.textContaining('private response'), findsNothing);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 5));
      expect(calls, before);
    },
  );

  testWidgets(
    'code staged for next launch does not offer to run an installer',
    (tester) async {
      final host = (await tester.runAsync(_Host.create))!;
      final kit = host.kit;
      final updater = AutoUpdater(
        kit,
        autoDownload: false,
        prepareToQuit: () async => fail('Unexpected quit'),
        quit: () async => fail('Unexpected quit'),
      );
      await tester.runAsync(() async {
        final patch = utf8.encode('patch');
        final release = Release(
          app: kit.app,
          channel: kit.channel,
          version: '1.2.0',
          target: kit.target,
          abi: kit.abi,
          notes: 'Code changes',
          baseline: kit.current,
          sequence: 1,
          installer: Artifact(
            'full.deb',
            200,
            sha256.convert(List.filled(200, 0)).toString(),
          ),
          aot: Artifact(
            'delta.aot',
            patch.length,
            sha256.convert(patch).toString(),
          ),
        );
        host.server['index.json'] = utf8.encode(await release.sign(host.key));
        host.server['delta.aot'] = patch;
        final offer = (await updater.checkForUpdates())!;
        expect(
          await kit.stageAot(
            offer,
            runningVersion: kit.current,
            stage: (bytes) async => expect(bytes, patch),
          ),
          isTrue,
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UpdatePanel(updater: updater)),
        ),
      );
      expect(find.text('Code changes'), findsOneWidget);
      expect(
        find.text('Code update ready for the next launch'),
        findsOneWidget,
      );
      expect(find.byType(FilledButton), findsNothing);
    },
  );

  testWidgets(
    'changing updater isolates busy state and late activation errors',
    (tester) async {
      Future<AutoUpdater> session() async {
        final host = await _Host.create();
        await host.stage('1.2.0');
        return AutoUpdater(
          host.kit,
          prepareToQuit: () async => false,
          quit: () async {},
        );
      }

      final first = (await tester.runAsync(session))!;
      final second = (await tester.runAsync(session))!;
      final pending = Completer<void>();
      final active = Completer<void>();
      Widget panel(AutoUpdater updater, Completer<void> gate) => MaterialApp(
        home: Scaffold(
          body: UpdatePanel(updater: updater, activate: () => gate.future),
        ),
      );
      final apply = find.widgetWithText(FilledButton, 'Apply update');
      bool enabled() => tester.widget<FilledButton>(apply).onPressed != null;
      await tester.pumpWidget(panel(first, pending));
      await tester.tap(apply);
      await tester.pump();
      expect(enabled(), isFalse);
      await tester.pumpWidget(panel(second, active));
      expect(enabled(), isTrue);
      await tester.tap(apply);
      await tester.pump();
      pending.completeError(StateError('stale'));
      await tester.pumpAndSettle();
      expect(enabled(), isFalse);
      expect(find.text('Update failed'), findsNothing);
      active.complete();
      await tester.pumpAndSettle();
      expect(enabled(), isTrue);
    },
  );

  testWidgets('pause and resume without failure feedback or asking to quit', (
    tester,
  ) async {
    final stream = StreamController<List<int>>();
    addTearDown(() => unawaited(stream.close()));
    late _Host host;
    final ranges = <String?>[];
    final adapter = MockClient.streaming((request, _) async {
      final path = request.url.pathSegments.last;
      final bytes = host.server[path]!;
      if (path == 'index.json') {
        return http.StreamedResponse(Stream.value(bytes), 200);
      }
      ranges.add(request.headers['range']);
      if (ranges.length == 1) {
        stream.add(bytes.sublist(0, 2));
        return http.StreamedResponse(
          stream.stream,
          200,
          headers: {'etag': '"x"'},
        );
      }
      return http.StreamedResponse(
        Stream.value(bytes.sublist(2)),
        206,
        headers: {'etag': '"x"', 'content-range': 'bytes 2-4/5'},
      );
    });
    host = (await tester.runAsync(() => _Host.create(client: adapter)))!;
    final updater = AutoUpdater(
      host.kit,
      autoDownload: false,
      prepareToQuit: () async => fail('Unexpected approval'),
      quit: () async => fail('Unexpected quit'),
    );
    await tester.runAsync(() async {
      await host.stage(
        '1.1.0',
        installer: true,
        notes: 'Fixes',
        download: false,
      );
      await updater.checkForUpdates();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: UpdatePanel(updater: updater)),
      ),
    );
    Future<void> waitFor(String text) async {
      for (var i = 0; i < 500; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (find.text(text).evaluate().isNotEmpty) return;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      fail('Panel did not show $text');
    }

    await tester.tap(find.text('Download'));
    await waitFor('Pause');
    expect(find.textContaining('40% · 2 B / 5 B'), findsOneWidget);
    await tester.tap(find.text('Pause'));
    await waitFor('Resume download');
    expect(find.text('1.1.0 · Paused'), findsOneWidget);
    expect(find.text('40% · 2 B / 5 B'), findsOneWidget);
    expect(find.text('Fixes'), findsOneWidget);
    expect(find.text('Update failed'), findsNothing);
    await tester.runAsync(() async {
      await updater.checkForUpdates();
    });
    await tester.pump();
    expect(host.kit.lastEvent?.phase, Phase.available);
    expect(updater.resumableBytes, 2);
    expect(find.text('40% · 2 B / 5 B'), findsOneWidget);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdatePanel(
            updater: updater,
            progressLabel: (event) => '${event.received} bytes salvos',
          ),
        ),
      ),
    );
    expect(find.text('2 bytes salvos'), findsOneWidget);
    await waitFor('Resume download');
    await tester.tap(find.text('Resume download'));
    await waitFor('Restart and install');
    expect(ranges, [null, 'bytes=2-4']);
    await tester.runAsync(() async {
      await updater.checkForUpdates();
    });
    await tester.pump();
    expect(find.text('Restart and install'), findsOneWidget);
    expect(find.text('Download'), findsNothing);
    expect(find.text('Update failed'), findsNothing);
  });

  testWidgets('discarding a staged update clears old panel notes and actions', (
    tester,
  ) async {
    final host = (await tester.runAsync(_Host.create))!;
    final kit = host.kit;
    final updater = AutoUpdater(
      kit,
      autoDownload: false,
      prepareToQuit: () async => fail('Unexpected quit'),
      quit: () async => fail('Unexpected quit'),
    );
    await tester.runAsync(() async {
      await host.stage('1.1.0', installer: true, notes: 'Changes');
      await updater.checkForUpdates();
      await updater.downloadUpdate();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: UpdatePanel(updater: updater)),
      ),
    );
    expect(find.text('Changes'), findsOneWidget);
    expect(find.text('Restart and install'), findsOneWidget);
    await tester.runAsync(() => kit.discardStaged(updater.available!.release));
    await tester.pumpAndSettle();
    expect(find.text('Changes'), findsNothing);
    expect(find.text('Check for updates'), findsOneWidget);
  });

  testWidgets('show local withdrawals on refresh and keep discard available', (
    tester,
  ) async {
    final host = (await tester.runAsync(_Host.create))!;
    final kit = host.kit;
    await tester.runAsync(() async {
      await host.stage('1.1.0');
      await kit.boot(utf8.decode);
      await kit.confirm();
      await host.stage('1.2.0', installer: true);
    });
    await tester.pumpWidget(_page(host, (_, _) async => true));
    await settle(tester);
    expect(find.textContaining(labels.withdrawn), findsNothing);
    await tester.runAsync(() async {
      final release = (await kit.recoveryStatus()).installer!;
      final policy = release.withRevocations(
        versions: {'1.1.0', '1.2.0', '1.3.0'},
        nextSequence: 1,
      );
      host.server['index.json'] = utf8.encode(await policy.sign(host.key));
      expect(await kit.check(), isNull);
    });
    final count = host.requests;
    await tester.tap(find.text(labels.refresh));
    await settle(tester);
    expect(
      find.text('Módulo selecionado · 1.1.0 · ${labels.withdrawn}'),
      findsOneWidget,
    );
    expect(
      find.text('Instalador baixado · 1.2.0 · ${labels.withdrawn}'),
      findsOneWidget,
    );
    expect(find.text('Maior versão confirmada · 1.1.0'), findsOneWidget);
    expect(find.textContaining('1.3.0'), findsNothing);
    await tester.tap(find.text(labels.discard));
    await settle(tester);
    expect(find.textContaining(labels.withdrawn), findsOneWidget);
    await tester.tap(find.text(labels.rollback));
    await settle(tester);
    expect(find.textContaining(labels.withdrawn), findsNothing);
    expect(find.text('Aplicativo original · 1.0.0'), findsOneWidget);
    expect(host.requests, count);
  });

  testWidgets('approve an offline rollback after veto and staged discard', (
    tester,
  ) async {
    final host = (await tester.runAsync(() async {
      final h = await _Host.create();
      for (final version in ['1.1.0', '1.2.0']) {
        await h.stage(version);
        await h.kit.boot(utf8.decode);
        await h.kit.confirm();
      }
      await h.stage('1.3.0', installer: true);
      return h;
    }))!;
    final requests = host.requests;
    final actions = <(RecoveryAction, String)>[];
    await tester.pumpWidget(
      _page(host, (action, release) async {
        actions.add((action, release.version));
        return actions.length > 1;
      }),
    );
    await settle(tester);
    expect(find.text('Instalador baixado · 1.3.0'), findsOneWidget);
    expect(find.text(labels.rollback), findsNothing);
    await tester.tap(find.text(labels.discard));
    await settle(tester);
    expect(find.text(labels.discard), findsOneWidget);
    await tester.tap(find.text(labels.discard));
    await settle(tester);
    expect(find.text(labels.discarded), findsOneWidget);
    expect(find.text('Módulo anterior · 1.1.0'), findsOneWidget);
    await tester.tap(find.text(labels.rollback));
    await settle(tester);
    expect(find.text(labels.restart), findsOneWidget);
    expect(find.text('Módulo selecionado · 1.1.0'), findsOneWidget);
    expect(find.text('Maior versão confirmada · 1.2.0'), findsOneWidget);
    expect(host.requests, requests);
    expect(actions, [
      (RecoveryAction.discard, '1.3.0'),
      (RecoveryAction.discard, '1.3.0'),
      (RecoveryAction.rollback, '1.2.0'),
    ]);
  });
  testWidgets(
    'block a changed release, refresh, and leave trial decisions to boot',
    (tester) async {
      final host = (await tester.runAsync(() async {
        final h = await _Host.create();
        await h.stage('1.1.0');
        return h;
      }))!;
      final consent = Completer<bool>();
      await tester.pumpWidget(_page(host, (_, _) => consent.future));
      await settle(tester);
      await tester.tap(find.text(labels.discard));
      await tester.pump();
      expect(
        tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
        isNull,
      );
      await tester.runAsync(() => host.stage('1.1.0', notes: 'Changed terms'));
      consent.complete(true);
      await settle(tester);
      expect(find.text(labels.failed), findsOneWidget);
      expect(find.text(labels.discard), findsNothing);
      await tester.tap(find.text(labels.refresh));
      await settle(tester);
      expect(find.text(labels.discard), findsOneWidget);
      await tester.runAsync(() => host.kit.boot(utf8.decode));
      await tester.tap(find.text(labels.refresh));
      await settle(tester);
      expect(
        find.text('Versão em teste aguardando confirmação · 1.1.0'),
        findsOneWidget,
      );
      expect(find.byType(OutlinedButton), findsNothing);
    },
  );
  testWidgets('an approval cannot outlive the selected host or the panel', (
    tester,
  ) async {
    final host = (await tester.runAsync(_Host.create))!;
    final other = (await tester.runAsync(_Host.create))!;
    for (final h in [host, other]) {
      await tester.runAsync(() => h.stage('1.1.0'));
    }
    final first = Completer<bool>();
    final second = Completer<bool>();
    await tester.pumpWidget(_page(host));
    await settle(tester);
    expect(find.byType(OutlinedButton), findsNothing);
    await tester.pumpWidget(_page(host, (_, _) => first.future));
    await tester.tap(find.text(labels.discard));
    await tester.pumpWidget(_page(other, (_, _) => second.future));
    await settle(tester);
    first.complete(true);
    await tester.pump();
    await tester.tap(find.text(labels.discard));
    await tester.pumpWidget(const SizedBox());
    second.complete(true);
    await tester.pump();
    for (final h in [host, other]) {
      expect((await tester.runAsync(h.kit.recoveryStatus))!.pending, isNotNull);
    }
  });
}
