// Exercise successive clients with distinct installation roots and no host paths.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/platform_updates.dart';
import 'package:flutter_update_kit/src/native_driver.dart'
    show createInstallerDriver;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final variant in [
    'blocks',
    'chunks',
    'rotate',
    'retired',
    'revoked',
    'disabled',
    'unknown',
    'missing',
    'corrupt',
    'explicit',
    'discard',
  ]) {
    test('reusable installer across native upgrades: $variant', () async {
      final dir = await Directory.systemTemp.createTemp('installer-seed-');
      addTearDown(() => dir.delete(recursive: true));
      final key = await Ed25519().newKeyPair();
      final pub = base64Encode((await key.extractPublicKey()).bytes);
      final next = await Ed25519().newKeyPair();
      final rotated = base64Encode((await next.extractPublicKey()).bytes);
      final chunks = variant != 'blocks';
      final size = chunks ? ContentChunk.minimum : Artifact.blockSize;
      final prefix = Uint8List(size);
      final data = Uint8List(size + 3)..setRange(size, size + 3, [4, 5, 6]);
      final hash = sha256.convert(prefix).toString();
      final tail = sha256.convert([4, 5, 6]).toString();
      final update = Artifact(
        'app.exe',
        data.length,
        sha256.convert(data).toString(),
        chunks: chunks ? [ContentChunk(size, hash), ContentChunk(3, tail)] : [],
        blocks: chunks ? [] : [hash, tail],
      );
      final rotate = variant == 'rotate' || variant == 'retired';
      Future<String> sign(bool first) => Release(
        app: 'app',
        channel: 'stable',
        target: 'windows-x64',
        version: first ? '2.0.0' : '3.0.0',
        installer: first ? Artifact('app.exe', size, hash) : update,
        sequence: first ? 1 : 2,
        revoked: {if (!first && variant == 'revoked') '2.0.0'},
      ).sign(!first && rotate ? next : key);
      var wire = await sign(true);
      var current = '1.0.0';
      final ranges = <String?>[];
      final transport = MockClient((request) async {
        if (request.url.path == '/feed') return http.Response(wire, 200);
        expect(request.url.path, '/app.exe');
        final range = request.headers['range'];
        ranges.add(range);
        if (current == '1.0.0') return http.Response.bytes(prefix, 200);
        if (range == null) return http.Response.bytes(data, 200);
        final span = '$size-${size + 2}';
        expect(range, 'bytes=$span');
        return http.Response.bytes(
          [4, 5, 6],
          206,
          headers: {'content-range': 'bytes $span/${data.length}'},
        );
      });
      UpdateKit open() {
        final newer = current != '1.0.0';
        final kit = UpdateKit(
          app: 'app',
          channel: 'stable',
          target: 'windows-x64',
          current: current,
          abi: '$current-abi',
          publicKey: newer && rotate ? rotated : pub,
          additionalPublicKeys: [if (newer && rotate) pub],
          revokedPublicKeys: {if (newer && variant == 'retired') pub},
          storage: dir,
          feed: Uri.https('update.invalid', '/feed'),
          client: transport,
          reusePreviousInstaller: !newer || variant != 'disabled',
        );
        return kit;
      }

      if (variant == 'blocks') {
        final config = DesktopFeed(
          app: 'app',
          target: 'windows-x64',
          publicKey: pub,
          directory: dir.path,
          url: Uri.https('update.invalid', '/feed'),
          reusePreviousInstaller: true,
          prepareToQuit: () async => false,
          quit: () async => fail('Unexpected quit'),
        );
        final host = http.runWithClient(
          () => PlatformUpdates.withDriver(
            createInstallerDriver(current, config),
          ),
          () => transport,
        );
        try {
          expect(await host.apply(expected: (await host.check())!), isFalse);
        } finally {
          host.dispose();
        }
      } else {
        final first = open();
        try {
          await first.download((await first.check())!);
          if (variant == 'discard') {
            await first.discardStaged((await first.pendingInstaller())!);
          }
        } finally {
          first.dispose();
        }
      }
      expect(ranges, [null]);
      ranges.clear();
      final locator = dir.listSync().whereType<File>().singleWhere(
        (f) => f.path.endsWith('.ref'),
      );
      expect(await locator.length(), 128);
      if (variant == 'missing') await locator.delete();
      if (variant == 'corrupt') await locator.writeAsString('../' * 42 + '..');
      current = variant == 'unknown' ? '2.0.1' : '2.0.0';
      wire = await sign(false);
      final second = open();
      addTearDown(second.dispose);
      final offer = (await second.check())!;
      final explicit = variant == 'explicit'
          ? File('${dir.path}/absent')
          : null;
      final reuse = ['blocks', 'chunks', 'rotate'].contains(variant);
      final estimate = await second.estimateDownload(
        offer,
        reuseFrom: explicit,
      );
      expect(estimate.bytes, reuse ? 3 : data.length);
      expect(ranges, isEmpty);
      await second.download(offer, reuseFrom: explicit);
      expect(ranges, [reuse ? 'bytes=$size-${size + 2}' : null]);
      expect(second.lastEvent!.transferred, estimate.bytes);
      expect((await second.pendingInstaller())!.version, '3.0.0');
    });
  }
}
