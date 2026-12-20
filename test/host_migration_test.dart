// Exercise a client with a preconfigured second origin and cumulative policy.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/diagnostics.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../tool/https_fixture.dart';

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
      final a = await root.createTemp('a-'), b = await root.createTemp('b-');
      final first = await HttpsFixture.start(a);
      final second = await HttpsFixture.start(b);
      addTearDown(second.close);
      final clients = _Destinations({
        first.feed.origin: first.client(),
        second.feed.origin: second.client(),
      });
      addTearDown(clients.close);
      final signer = await Ed25519().newKeyPair();
      final key = await signer.extractPublicKey();
      final original = File(p.join(root.path, 'v2.AppImage'));
      await original.writeAsString('old installer');
      final offer = Release(
        app: 'demo',
        channel: 'stable',
        target: 'linux-x64',
        version: '2.0.0',
        sequence: 1,
        rollout: 5,
        notes: 'private draft contents',
        installer: await Artifact.fromFile(original),
      );
      Future<void> deploy(Release release, Directory site) async {
        final manifest = await File(p.join(root.path, 'update.json'))
            .writeAsString(await release.sign(signer));
        final publication = await Publication.open(manifest, key);
        await publication.publishDirectory(site, promote: false);
        await publication.publishDirectory(site, promote: true);
      }

      final storage = await root.createTemp('private-user-device-');
      UpdateKit open({bool mirror = true}) => UpdateKit(
        app: offer.app,
        target: offer.target,
        channel: offer.channel,
        current: '1.0.0',
        abi: 'installer',
        publicKey: base64Encode(key.bytes),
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
      await deploy(offer, a);
      final old = open();
      final previous = (await old.check())!;
      await old.download(previous);
      await old.close();
      expect(clients.attempts.toSet(), {first.feed.origin});
      final paused = offer.withHealth(
        RolloutHealth(
          version: offer.version,
          samples: 1,
          failures: 0,
          minimumSamples: 5,
          maxFailureBasisPoints: 100,
        ),
        nextSequence: 2,
        requestedRollout: 50,
      );
      expect(paused.rollout, 0);
      await deploy(paused, a);
      final withdrawn = paused.withRevocations(
        versions: {offer.version},
        nextSequence: 3,
      );
      await deploy(withdrawn, a);
      await deploy(withdrawn, b);
      await first.close();
      final replacement = await File(p.join(root.path, 'v3.AppImage'))
          .writeAsString('new installer');
      final fixed = Release(
        app: offer.app,
        channel: offer.channel,
        target: offer.target,
        version: '3.0.0',
        sequence: 4,
        revoked: withdrawn.revoked,
        installer: await Artifact.fromFile(replacement),
      );
      await deploy(fixed, b);
      final hardcoded = open(mirror: false);
      await expectLater(
        hardcoded.check(),
        throwsA(isA<http.ClientException>()),
      );
      expect((await hardcoded.policyObservation())!.release.sequence, 1);
      await hardcoded.close();
      final rejoined = open();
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
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );
}
