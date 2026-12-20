// Rehearse two successive, signed promotions with a real TLS connection.
// Use deterministic blocks to make range reuse independent of Flutter output.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:path/path.dart' as p;

import '../tool/staged_feed.dart';

void main() {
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
