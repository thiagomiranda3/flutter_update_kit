// Exercise a client with a preconfigured second origin and cumulative policy.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/diagnostics.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../tool/https_fixture.dart';
import '../tool/backup_drill.dart' as drill;

class _Destinations extends http.BaseClient {
  final Map<String, http.Client> origins;
  final attempts = <String>[];
  final blocked = <String>[];
  _Destinations(this.origins);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final origin = request.url.origin;
    attempts.add(origin);
    final client = origins[origin];
    if (client == null) {
      blocked.add(origin);
      throw StateError('Undeclared destination');
    }
    return client.send(request);
  }

  @override
  void close() {
    for (final client in origins.values) {
      client.close();
    }
  }
}

void main() {
  test(
    'a returning client uses only the pinned origins after a missed withdrawal',
    () async {
      final root = await Directory.systemTemp.createTemp('kit-origins-');
      addTearDown(() => root.delete(recursive: true));
      final path = Platform.environment['KIT_TEST_BACKUP'];
      final archive = path == null
          ? Directory(p.join(root.path, 'backup'))
          : Directory(path);
      final fingerprint = path == null
          ? await drill.createBackup(archive)
          : Platform.environment['KIT_TEST_FINGERPRINT']!;
      await expectLater(
        drill.readBackup(archive, 'invalid'),
        throwsFormatException,
      );
      final backup = await drill.readBackup(archive, fingerprint);
      final [initial, pause, withdrawal, correction] = backup.releases;
      final key = backup.old;
      final offer = initial.release;
      expect(offer.rollout, 5);
      expect(pause.release.rollout, 0);
      expect(withdrawal.release.revoked, {offer.version});
      final a = await root.createTemp('a-'), b = await root.createTemp('b-');
      final first = await HttpsFixture.start(a);
      final second = await HttpsFixture.start(b);
      addTearDown(second.close);
      final clients = _Destinations({
        first.feed.origin: first.client(),
        second.feed.origin: second.client(),
      });
      addTearDown(clients.close);
      Future<void> deploy(Publication publication, Directory site) async {
        for (final promote in [false, true]) {
          await publication.publishDirectory(
            site,
            promote: promote,
            previousPublicKey: publication == correction ? key : null,
          );
        }
      }

      final storage = await root.createTemp('private-user-device-');
      UpdateKit open({
        bool mirror = true,
        bool rotated = false,
        bool retired = false,
      }) => UpdateKit(
        app: offer.app,
        target: offer.target,
        channel: offer.channel,
        current: '1.0.0',
        abi: 'installer',
        publicKey: base64Encode(key.bytes),
        additionalPublicKeys: [if (rotated) base64Encode(backup.next.bytes)],
        revokedPublicKeys: {if (retired) base64Encode(key.bytes)},
        minimumSequence: rotated ? 4 : 1,
        exclusiveStorage: true,
        recheckInstallers: true,
        cohort: 3,
        feed: first.feed,
        client: clients,
        storage: storage,
        retries: 0,
        timeout: const Duration(seconds: 3),
        mirrors: [if (mirror) second.feed.resolve('.')],
      );
      await deploy(initial, a);
      final old = open();
      final previous = (await old.check())!;
      await old.download(previous);
      await old.close();
      expect(clients.attempts.toSet(), {first.feed.origin});
      await deploy(pause, a);
      await deploy(withdrawal, a);
      await deploy(withdrawal, b);
      await first.close();
      await deploy(correction, b);
      final hardcoded = open(mirror: false);
      await expectLater(
        hardcoded.check(),
        throwsA(isA<http.ClientException>()),
      );
      expect((await hardcoded.policyObservation())!.release.sequence, 1);
      await hardcoded.close();
      final legacy = open();
      await expectLater(legacy.check(), throwsFormatException);
      expect((await legacy.policyObservation())!.release.sequence, 1);
      await legacy.close();
      final rejoined = open(rotated: true);
      addTearDown(rejoined.close);
      final diagnostics = UpdateDiagnostics(rejoined);
      addTearDown(diagnostics.close);
      final next = (await rejoined.check())!;
      expect(await rejoined.revokedVersions(), {offer.version});
      expect(await rejoined.pendingInstaller(), isNull);
      await expectLater(rejoined.download(previous), throwsStateError);
      await rejoined.download(next);
      expect((await rejoined.pendingInstaller())!.version, '3.0.0');
      expect(clients.attempts.toSet(), {first.feed.origin, second.feed.origin});
      expect(clients.blocked, isEmpty);
      expect(await diagnostics.reviewAttachment((_) async => false), isNull);
      final preview = diagnostics.exportJson();
      final reviewed = (await diagnostics.reviewAttachment((json) async {
        expect(json, preview);
        // A subsequent event must not change the previously reviewed bytes.
        await rejoined.check();
        return true;
      }))!;
      expect(reviewed, preview);
      expect(diagnostics.exportJson(), isNot(preview));
      for (final private in [
        '127.0.0.1',
        'https',
        'draft',
        'private-user-device',
        root.path,
        base64Encode(key.bytes),
      ]) {
        expect(reviewed, isNot(contains(private)));
      }
      expect((jsonDecode(reviewed)['events'] as List), isNotEmpty);
      await rejoined.close();
      final retired = open(rotated: true, retired: true);
      addTearDown(retired.close);
      expect((await retired.pendingInstaller())?.version, '3.0.0');
      expect(await retired.revokedVersions(), {'2.0.0'});
      expect((await retired.policyObservation())!.release.sequence, 4);
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );
}
