// Rehearse two successive, signed promotions with a real TLS connection.
// Use deterministic blocks to make range reuse independent of Flutter output.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:flutter_update_kit/src/remote_publication.dart';
import 'package:path/path.dart' as p;

import '../tool/https_fixture.dart';

import '../tool/staged_feed.dart';

void main() {
  test(
    'a private HTTPS origin requires grants for the feed and each range',
    () async {
      final root = await Directory.systemTemp.createTemp('kit-https-grants-');
      addTearDown(() => root.delete(recursive: true));
      final signer = await Ed25519().newKeyPair();
      final site = await root.createTemp('origin-');
      const query = 'grant=fixture';
      final host = await HttpsFixture.start(site, requiredQuery: query);
      addTearDown(host.close);
      final client = host.client();
      addTearDown(client.close);
      final installer = await File(p.join(site.path, 'demo.AppImage'))
          .writeAsBytes(Uint8List(Artifact.blockSize + 1024));
      final release = Release(
        app: 'example.desktop',
        channel: 'stable',
        target: 'linux-x64',
        version: '2.0.0',
        sequence: 2,
        installer: await Artifact.fromFile(installer, differential: true),
      );
      final manifest = await File(p.join(site.path, 'update.json'))
          .writeAsString(await release.sign(signer));
      final public = await signer.extractPublicKey();
      final source = await Publication.open(manifest, public);
      await expectLater(
        verifyRemoteAssets(source, host.feed, client, live: true),
        throwsFormatException,
      );
      await verifyRemoteAssets(
        source,
        host.feed,
        client,
        live: true,
        getGrants: {
          for (final name in ['update.json', 'demo.AppImage'])
            name: '${host.feed.resolve(name)}?$query',
        },
      );
      expect(host.rangeRequests, 1);
      final granted = <String?>[];
      final kit = UpdateKit(
        app: release.app,
        target: release.target,
        channel: release.channel,
        current: '1.0.0',
        abi: 'installer-only',
        publicKey: base64Encode(public.bytes),
        storage: await root.createTemp('client-'),
        feed: host.feed,
        client: client,
        presign: (object, headers) async {
          granted.add(headers['Range']);
          return object.replace(query: query);
        },
      );
      addTearDown(kit.close);
      final previous = await File(p.join(root.path, 'previous.AppImage'))
          .writeAsBytes(Uint8List(Artifact.blockSize));
      final offer = (await kit.check())!;
      await kit.download(offer, reuseFrom: previous);
      expect(
        granted,
        contains('bytes=${Artifact.blockSize}-${Artifact.blockSize + 1023}'),
      );
      expect(host.rangeRequests, 2);
      expect(
        (await kit.pendingInstaller())?.installer?.digest,
        release.installer!.digest,
      );
    },
    skip: !Platform.isLinux && !Platform.isMacOS,
  );

  test(
    'retries interrupted staging and downloads only changed ranges twice',
    () async {
      final root = await Directory.systemTemp.createTemp('kit-https-publish-');
      addTearDown(() => root.delete(recursive: true));
      final signer = await Ed25519().newKeyPair();
      final public = await signer.extractPublicKey();
      final site = await StagedFeed.start(root, public);
      final host = site.host;
      addTearDown(host.close);
      final storage = Directory(p.join(root.path, 'state'));
      final bytes = Uint8List(Artifact.blockSize + 1024);
      File? previous;
      for (var n = 1; n <= 3; n++) {
        final source = await root.createTemp('release-');
        bytes.last = n;
        final installer = await File(p.join(source.path, 'kit-$n.AppImage'))
            .writeAsBytes(bytes);
        final release = Release(
          app: 'example.desktop',
          channel: 'stable',
          target: 'linux-x64',
          version: '$n.0.0',
          sequence: n,
          installer: await Artifact.fromFile(installer, differential: true),
        );
        final manifest = await File(p.join(source.path, 'update.json'))
            .writeAsString(await release.sign(signer));
        final publication = await Publication.open(manifest, public);
        await site.publish(publication, interrupt: n == 2);
        if (previous != null) {
          final start = host.bytesServed;
          final ranges = host.rangeRequests;
          final client = host.client();
          final kit = UpdateKit(
            app: release.app,
            channel: release.channel,
            target: release.target,
            current: '${n - 1}.0.0',
            abi: 'installer-only',
            publicKey: base64Encode(public.bytes),
            feed: host.feed,
            client: client,
            storage: storage,
            exclusiveStorage: true,
            retries: 0,
            recheckInstallers: true,
          );
          try {
            final offer = (await kit.check())!;
            expect(offer.release.sequence, n);
            await kit.download(offer, reuseFrom: previous);
            expect(
              (await kit.pendingInstaller())?.installer?.digest,
              release.installer!.digest,
            );
            expect(host.rangeRequests - ranges, 1);
            expect(
              host.bytesServed - start,
              1024 + 2 * await manifest.length(),
            );
          } finally {
            await kit.close();
            client.close();
          }
        }
        previous = installer;
      }
    },
    skip: !Platform.isLinux && !Platform.isMacOS,
  );
}
