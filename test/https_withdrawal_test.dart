// A private HTTPS feed, disposable signing keys and inert installer bytes.
// Exercise the pending installer journal without calling the native launcher.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:path/path.dart' as p;

import '../tool/https_fixture.dart';

void main() {
  test(
    'withdraws a verified installer and recovers across signing key rotation',
    () async {
      final root = await Directory.systemTemp.createTemp('kit-withdraw-');
      addTearDown(() => root.delete(recursive: true));
      final site = await root.createTemp('public-');
      final source = await root.createTemp('source-');
      final storage = await root.createTemp('state-');
      final host = await HttpsFixture.start(site);
      addTearDown(host.close);
      final client = host.client();
      addTearDown(client.close);
      final original = await Ed25519().newKeyPair();
      final replacement = await Ed25519().newKeyPair();
      final old = await original.extractPublicKey();
      final oldKey = base64Encode(old.bytes);
      final newKey = base64Encode((await replacement.extractPublicKey()).bytes);

      Future<Artifact> installer(String version) async {
        final file = await File(p.join(source.path, 'demo-$version.AppImage'))
            .writeAsString('inert installer $version');
        return Artifact.fromFile(file);
      }

      Future<void> publish(
        Release release,
        SimpleKeyPair signer, {
        SimplePublicKey? previous,
      }) async {
        final manifest = await File(p.join(source.path, 'update.json'))
            .writeAsString(await release.sign(signer));
        final publication = await Publication.open(
          manifest,
          await signer.extractPublicKey(),
        );
        for (final promote in [false, true]) {
          await publication.publishDirectory(
            site,
            promote: promote,
            previousPublicKey: previous,
          );
        }
      }

      final offered = Release(
        app: 'example.desktop',
        target: 'linux-x64',
        channel: 'stable',
        version: '2.0.0',
        sequence: 1,
        installer: await installer('2.0.0'),
      );
      final withdrawn = offered.withRevocations(
        versions: {offered.version},
        nextSequence: 2,
      );
      final recovery = Release(
        app: offered.app,
        target: offered.target,
        channel: offered.channel,
        version: '3.0.0',
        sequence: 3,
        revoked: withdrawn.revoked,
        installer: await installer('3.0.0'),
      );

      // Keep the original primary key so every restart opens the same journal.
      UpdateKit open({bool overlap = false, bool retireOld = false}) {
        final kit = UpdateKit(
          app: offered.app,
          target: offered.target,
          channel: offered.channel,
          current: '1.0.0',
          abi: 'installer-only',
          storage: storage,
          exclusiveStorage: true,
          publicKey: oldKey,
          additionalPublicKeys: [if (overlap || retireOld) newKey],
          revokedPublicKeys: {if (retireOld) oldKey},
          minimumSequence: overlap || retireOld ? recovery.sequence : 1,
          feed: host.feed,
          client: client,
          retries: 0,
          recheckInstallers: true,
          installerTrust: (_) async => fail('Unexpected installer handoff'),
        );
        addTearDown(kit.close);
        return kit;
      }

      await publish(offered, original);
      final legacy = open();
      final offer = (await legacy.check())!;
      await legacy.download(offer);
      expect(
        (await legacy.pendingInstaller())?.installer?.digest,
        offered.installer!.digest,
      );

      await publish(withdrawn, original);
      expect(await legacy.check(), isNull);
      expect(await legacy.revokedVersions(), withdrawn.revoked);
      expect(await legacy.pendingInstaller(), isNull);
      await expectLater(legacy.download(offer), throwsStateError);
      await legacy.close();

      // An overlapping trust set still enforces the embedded sequence floor.
      final guarded = open(overlap: true);
      expect(await guarded.revokedVersions(), withdrawn.revoked);
      await expectLater(guarded.check(), throwsFormatException);
      await guarded.close();

      await publish(recovery, replacement, previous: old);
      final unrotated = open();
      await expectLater(unrotated.check(), throwsFormatException);
      expect((await unrotated.policyObservation())?.release.sequence, 2);
      expect(await unrotated.pendingInstaller(), isNull);
      await unrotated.close();

      final updated = open(overlap: true);
      final next = (await updated.check())!;
      expect(next.release.sequence, recovery.sequence);
      expect(next.release.revoked, withdrawn.revoked);
      await updated.download(next);
      expect((await updated.pendingInstaller())?.version, recovery.version);
      await updated.close();

      final retired = open(retireOld: true);
      expect(await retired.revokedVersions(), withdrawn.revoked);
      expect(
        (await retired.pendingInstaller())?.installer?.digest,
        recovery.installer!.digest,
      );
    },
    skip: !Platform.isLinux && !Platform.isMacOS
        ? 'Requires Linux or macOS and OpenSSL'
        : false,
  );
}
