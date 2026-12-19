// Exercise the common desktop configuration with real artifacts and disk cache.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/platform_updates.dart';
import 'package:flutter_update_kit/src/native_driver.dart'
    show createInstallerDriver;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'a previous desktop installer seeds a verified cache across sessions',
    () async {
      final root = await Directory.systemTemp.createTemp('feed-');
      addTearDown(() => root.delete(recursive: true));
      final key = await Ed25519().newKeyPair();
      final public = base64Encode((await key.extractPublicKey()).bytes);
      final file = await File('${root.path}/update.AppImage')
          .writeAsBytes(List.filled(131072, 7));
      final asset = await Artifact.fromFile(file, fastCdc: true);
      final feeds = <String>[];
      var saves = 0;
      for (final current in ['1.0.0', '1.1.0']) {
        final version = current == '1.0.0' ? '1.1.0' : '1.2.0';
        final envelope = await Release(
          app: 'demo',
          channel: 'stable',
          target: 'linux-x64',
          installer: asset,
          version: version,
        ).sign(key);
        final config = DesktopFeed(
          app: 'demo',
          target: 'linux-x64',
          publicKey: public,
          directory: root.path,
          url: Uri.https('updates.invalid', '/desktop/feed.json'),
          previousInstaller: current == '1.0.0' ? file.absolute.path : null,
          mirrors: [Uri.https('mirror.invalid', '/public/')],
          cacheBytes: asset.size,
          prepareToQuit: () async {
            saves++;
            return false;
          },
          quit: () async => fail('Unexpected quit'),
        );
        final updates = http.runWithClient(
          () => Platform.isLinux
              ? PlatformUpdates(version: current, desktop: config)
              : PlatformUpdates.withDriver(
                  createInstallerDriver(current, config),
                ),
          () => MockClient((request) async {
            expect(
              request.url.pathSegments.last,
              'feed.json',
              reason: 'No artifact download expected',
            );
            feeds.add(request.url.toString());
            return request.url.host == 'updates.invalid'
                ? http.Response('', 503)
                : http.Response(envelope, 200);
          }),
        );
        try {
          final offer = (await updates.check())!;
          expect(offer.version, version);
          expect(await updates.apply(expected: offer), isFalse);
        } finally {
          updates.dispose();
        }
        if (await file.exists()) await file.delete();
      }
      expect(saves, 2);
      expect(feeds, [
        for (var i = 0; i < 4; i++) ...[
          'https://updates.invalid/desktop/feed.json',
          'https://mirror.invalid/public/feed.json',
        ],
      ]);
    },
  );
  for (final decoder in [false, true]) {
    test(
      'relative desktop paths cannot depend on the working directory (decoder=$decoder)',
      () {
        final config = DesktopFeed(
          app: 'demo',
          target: 'windows-x64',
          publicKey: '',
          directory: 'example',
          url: Uri.https('updates.invalid', '/feed.json'),
          previousInstaller: decoder ? null : 'previous.exe',
          zstdPath: decoder ? 'zstd' : null,
          prepareToQuit: () async => false,
          quit: () async {},
        );
        expect(
          () => createInstallerDriver('1.0.0', config),
          throwsArgumentError,
        );
      },
    );
  }
}
