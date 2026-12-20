// Exercise install vetoes, interrupted migration and external launch recovery.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('kit-hooks-');
    addTearDown(() => root.delete(recursive: true));
  });

  test(
    'a crash after the profile write requires explicit reconciliation',
    () async {
      final calls = <HostEvent>[];
      final draft = File(p.join(root.path, 'draft'));
      HostLifecycle open() => HostLifecycle(
        directory: root,
        onEvent: (event) async {
          calls.add(event);
          if (event.phase == HostPhase.afterUpdate) {
            await draft.writeAsString('edited', flush: true);
            throw StateError('interrupted');
          }
          return true;
        },
      );
      await open().confirmHealthy('1.0.0');
      await open().confirmHealthy('1.0.0');
      await expectLater(open().confirmHealthy('2.0.0'), throwsStateError);
      await expectLater(
        open().confirmHealthy('2.0.0'),
        throwsA(isA<InterruptedHostHook>()),
      );
      await expectLater(
        open().resolve('3.0.0', completed: true),
        throwsStateError,
      );
      expect(await draft.readAsString(), 'edited');
      await open().resolve('2.0.0', completed: true);
      await open().confirmHealthy('2.0.0');
      expect(calls, [
        (phase: HostPhase.firstRun, previous: null, version: '1.0.0'),
        (phase: HostPhase.afterUpdate, previous: '1.0.0', version: '2.0.0'),
      ]);
    },
  );

  test(
    'timing out cannot release a second callback or commit a late answer',
    () async {
      final start = Completer<void>();
      final late = Completer<bool>();
      final hooks = HostLifecycle(
        directory: root,
        timeout: const Duration(milliseconds: 150),
        onEvent: (_) {
          start.complete();
          return late.future;
        },
      );
      var calls = 0;
      final other = HostLifecycle(
        directory: root,
        onEvent: (_) => ++calls == 1,
      );
      final failure = expectLater(
        hooks.confirmHealthy('1.0.0'),
        throwsA(isA<TimeoutException>()),
      );
      await start.future;
      await expectLater(
        other.confirmHealthy('1.0.0'),
        throwsA(isA<UpdateStorageBusy>()),
      );
      await failure;
      await expectLater(hooks.beforeUninstall('1.0.0'), throwsStateError);
      late.complete(true);
      await Future<void>.delayed(Duration.zero);
      await expectLater(
        other.confirmHealthy('1.0.0'),
        throwsA(isA<InterruptedHostHook>()),
      );
      expect(calls, 0);
      await other.resolve('1.0.0', completed: false);
      await other.confirmHealthy('1.0.0');
      expect(await other.beforeUninstall('1.0.0'), isFalse);
      expect(calls, 2);
    },
  );

  test('malformed markers never silently repeat first run', () async {
    final marker = File(p.join(root.path, 'host-lifecycle.json'));
    final hooks = HostLifecycle(
      directory: root,
      onEvent: (_) => fail('Unexpected call'),
    );
    for (final content in [
      '{}',
      '{',
      ' ' * 1025,
      '{"schema":1,"healthy":"?","pending":null}',
    ]) {
      await marker.writeAsString(content);
      await expectLater(hooks.confirmHealthy('1.0.0'), throwsFormatException);
      expect(await marker.readAsString(), content);
    }
  });

  test('explicit restart, exit veto, cancellation and handoff failure keep staging', () async {
    final key = await Ed25519().newKeyPair();
    final file = await File(p.join(root.path, 'setup.exe'))
        .writeAsBytes([1, 2, 3]);
    final release = Release(
      app: 'demo',
      channel: 'stable',
      version: '2.0.0',
      target: 'windows-x64',
      installer: await Artifact.fromFile(file),
    );
    final manifest = await release.sign(key);
    final client = MockClient(
      (r) async => r.url.path.endsWith('.exe')
          ? http.Response.bytes(await file.readAsBytes(), 200)
          : http.Response(manifest, 200),
    );
    addTearDown(client.close);
    final kit = UpdateKit(
      app: release.app,
      channel: release.channel,
      target: release.target,
      abi: 'installer-only',
      current: '1.0.0',
      storage: root,
      client: client,
      feed: Uri.https('updates.invalid', '/update.json'),
      publicKey: base64Encode((await key.extractPublicKey()).bytes),
      installerTrust: (_) async => false,
    );
    addTearDown(kit.close);
    final order = <String>[];
    var cancel = false;
    var veto = true;
    late AutoUpdater updater;
    final hooks = HostLifecycle(
      directory: Directory(p.join(root.path, 'lifecycle')),
      onEvent: (event) {
        order.add(event.phase.name);
        if (cancel) updater.cancel();
        if (event.phase == HostPhase.failure) {
          throw StateError('observer failed');
        }
        return true;
      },
    );
    updater = AutoUpdater(
      kit,
      autoInstallOnAppQuit: true,
      lifecycle: hooks,
      prepareToQuit: () async {
        order.add('save');
        return !veto;
      },
      quit: () async => fail('Rejected installer cannot quit'),
    );
    await updater.checkForUpdates();
    expect(await updater.quitAndInstall(expected: release), isFalse);
    expect(order, ['beforeUpdate', 'restart', 'save']);
    order.clear();
    cancel = true;
    expect(await updater.quitAndInstall(expected: release), isFalse);
    expect(order, ['beforeUpdate']);
    order.clear();
    cancel = veto = false;
    await expectLater(updater.onExitRequested(), throwsFormatException);
    expect(order, ['beforeUpdate', 'save', 'failure']);
    expect((await kit.pendingInstaller())?.version, '2.0.0');
    expect(
      await File(p.join(hooks.directory.path, 'host-lifecycle.json')).exists(),
      isFalse,
    );
  });

  test(
    'failed trial emits failure and rollback once and preserves both drafts',
    () async {
      final key = await Ed25519().newKeyPair();
      Future<BundleSlot> slot(String version, String script) async {
        final dir = await root.createTemp('slot-');
        final entry = await File(p.join(dir.path, 'run'))
            .writeAsString('#!/bin/sh\n$script\n');
        expect((await Process.run('chmod', ['700', entry.path])).exitCode, 0);
        return BundleSlot(
          dir,
          version,
          await signBundle(dir, 'demo', version, 'run', key),
        );
      }

      final base = await slot('1.0.0', r'echo "UPDATE_READY $UPDATE_TRIAL"');
      final next = await slot(
        '2.0.0',
        r'echo changed > "$UPDATE_PROFILE/draft" && exit 17',
      );
      final profiles = MigrationProfiles(
        Directory(p.join(root.path, 'profiles')),
      );
      await profiles.original.create(recursive: true);
      final draft = await File(p.join(profiles.original.path, 'draft'))
          .writeAsString('original');
      final events = <HostEvent>[];
      final supervisor = BundleSupervisor(
        app: 'demo',
        entry: 'run',
        profiles: profiles,
        key: await key.extractPublicKey(),
        journal: File(p.join(root.path, 'journal')),
        lifecycle: HostLifecycle(
          directory: root,
          onEvent: (event) {
            events.add(event);
            return false;
          },
        ),
      );
      for (var i = 0; i < 2; i++) {
        expect((await supervisor.run(base, next)).rolledBack, isTrue);
      }
      expect(events, [
        (phase: HostPhase.failure, version: '2.0.0', previous: '1.0.0'),
        (phase: HostPhase.rollback, version: '1.0.0', previous: '2.0.0'),
      ]);
      expect(await draft.readAsString(), 'original');
      final retained = (await supervisor.listProfiles()).singleWhere(
        (profile) => profile.role == ProfileRole.retained,
      );
      expect(
        await File(p.join(profiles.root.path, retained.name, 'draft'))
            .readAsString(),
        'changed\n',
      );
    },
    skip: Platform.isWindows,
  );
}
