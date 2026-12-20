// Run the actual publisher commands with a process-local TLS client factory.
// The document root remains unpromoted until all signed HTTP responses pass.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../bin/update_kit.dart' as cli;
import '../tool/https_fixture.dart';

void main() {
  final zstd = Platform.environment['KIT_TEST_ZSTD'];
  test(
    'verify-remote checks an installer and real compressed frames before promotion',
    () async {
      final root = await Directory.systemTemp.createTemp('kit-remote-cli-');
      addTearDown(() => root.delete(recursive: true));
      final site = await root.createTemp('public-');
      final host = await HttpsFixture.start(site);
      addTearDown(host.close);
      final file = await File(p.join(root.path, 'demo.AppImage'))
          .writeAsBytes(Uint8List(ContentChunk.maximum + 1024));
      final installer = await Artifact.fromFile(file, zstdPath: zstd);
      expect(installer.hasZstd, isTrue);
      expect(installer.chunks.length, greaterThan(1));
      final signer = await Ed25519().newKeyPair();
      final key = base64Encode((await signer.extractPublicKey()).bytes);
      final release = Release(
        app: 'test',
        target: 'linux-x64',
        channel: 'stable',
        version: '2.0.0',
        sequence: 2,
        installer: installer,
      );
      final manifest = await File(p.join(root.path, 'update.json'))
          .writeAsString(await release.sign(signer));
      final publish = [
        'publish',
        '--provider',
        'static',
        manifest.path,
        key,
        site.path,
      ];
      final live = File(p.join(site.path, 'update.json'));
      await cli.main(publish);
      final sidecar = File(p.join(site.path, 'demo.AppImage.zst'));
      final signed = await sidecar.readAsBytes();
      final saved = exitCode;
      addTearDown(() => exitCode = saved);
      Future<int> check() async {
        exitCode = 0;
        await http.runWithClient(
          () => cli.main([
            'verify-remote',
            manifest.path,
            key,
            host.feed.toString(),
          ]),
          host.client,
        );
        return exitCode;
      }

      final damaged = Uint8List.fromList(signed);
      damaged.last ^= 1;
      await sidecar.writeAsBytes(damaged);
      expect(await check(), 1);
      expect(await live.exists(), isFalse);
      await sidecar.writeAsBytes(signed);
      final prior = host.bytesServed;
      final ranges = host.rangeRequests;
      expect(await check(), 0);
      expect(host.bytesServed - prior, installer.size + signed.length + 2);
      expect(host.rangeRequests - ranges, 2);
      expect(await live.exists(), isFalse);
      await cli.main([...publish, '--promote']);
      expect(await live.readAsString(), await manifest.readAsString());
    },
    skip: zstd == null || (!Platform.isLinux && !Platform.isMacOS)
        ? 'Requires KIT_TEST_ZSTD, Linux or macOS and OpenSSL'
        : false,
  );
}
