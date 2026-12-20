// Exercise the common desktop configuration with real artifacts and disk cache.
import 'dart:async';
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
    'desktop compares the release version and keeps the Flutter build visible',
    () async {
      final root = await Directory.systemTemp.createTemp('feed-version-');
      addTearDown(() => root.delete(recursive: true));
      final key = await Ed25519().newKeyPair();
      const installed = '1.0.0-beta.2+41';
      final config = DesktopFeed(
        url: Uri.https('example.invalid', '/feed.json'),
        app: 'demo',
        channel: 'beta',
        target: 'linux-x64',
        directory: root.path,
        publicKey: base64Encode((await key.extractPublicKey()).bytes),
        prepareToQuit: () async => false,
        quit: () async => fail('Unexpected quit'),
      );
      final file = await File('${root.path}/demo.AppImage')
          .writeAsBytes([1, 2]);
      final asset = await Artifact.fromFile(file);
      var version = '1.0.0-beta.2';
      final session = http.runWithClient(
        () => PlatformUpdates.withDriver(
          createInstallerDriver(installed, config),
          version: installed,
        ),
        () => MockClient(
          (_) async => http.Response(
            await Release(
              app: 'demo',
              channel: 'beta',
              target: 'linux-x64',
              version: version,
              installer: asset,
            ).sign(key),
            200,
          ),
        ),
      );
      addTearDown(session.dispose);
      expect(await session.check(), isNull);
      expect(session.status.currentVersion, installed);
      version = '1.0.0-beta.3';
      expect((await session.check())?.version, version);
      expect(
        () => createInstallerDriver('1.0.0+bad build', config),
        throwsFormatException,
      );
    },
  );

  test('awaiting platform close transfers the desktop storage lock', () async {
    final root = await Directory.systemTemp.createTemp('driver-lock');
    addTearDown(() => root.delete(recursive: true));
    final config = DesktopFeed(
      url: Uri.https('example.invalid', '/update.json'),
      app: 'demo',
      target: 'windows-x64',
      directory: root.path,
      exclusiveStorage: true,
      retries: 0,
      prepareToQuit: () async => false,
      quit: () async {},
      publicKey: base64Encode(List.filled(32, 7)),
    );
    var requests = 0;
    PlatformUpdates open() => http.runWithClient(
      () => PlatformUpdates.withDriver(createInstallerDriver('1.0.0', config)),
      () => MockClient((_) async {
        requests++;
        return http.Response('', 404);
      }),
    );
    final owner = open();
    final next = open();
    addTearDown(owner.close);
    addTearDown(next.close);
    await expectLater(owner.check(), throwsA(isA<UpdateHttpException>()));
    expect(requests, 1);
    await expectLater(next.check(), throwsA(isA<UpdateStorageBusy>()));
    expect(requests, 1);
    await owner.close();
    await expectLater(next.check(), throwsA(isA<UpdateHttpException>()));
    expect(requests, 2);
  });

  for (final github in [false, true]) {
    test(
      'desktop transport limits reach the client (github=$github)',
      () async {
        final root = await Directory.systemTemp.createTemp('transport-');
        addTearDown(() => root.delete(recursive: true));
        final key = base64Encode(List.filled(32, 0));
        DesktopFeed config({int parallelism = 1}) => github
            ? GitHubDesktopFeed(
                app: 'demo',
                target: 'linux-x64',
                directory: root.path,
                publicKey: key,
                source: GitHubReleases(
                  owner: 'demo',
                  repository: 'app',
                  manifest: 'feed.json',
                ),
                prepareToQuit: () async => false,
                quit: () async {},
                retries: 0,
                parallelism: parallelism,
                timeout: const Duration(milliseconds: 250),
              )
            : DesktopFeed(
                app: 'demo',
                target: 'linux-x64',
                directory: root.path,
                publicKey: key,
                url: Uri.https('example.invalid', '/feed.json'),
                prepareToQuit: () async => false,
                quit: () async {},
                retries: 0,
                parallelism: parallelism,
                timeout: const Duration(milliseconds: 250),
              );
        expect(
          () => createInstallerDriver('1.0.0', config(parallelism: 9)),
          throwsFormatException,
        );
        final delayed = Completer<http.Response>();
        var calls = 0;
        final session = http.runWithClient(
          () => PlatformUpdates.withDriver(
            createInstallerDriver('1.0.0', config()),
          ),
          () => MockClient((r) async {
            if (++calls == 1) return http.Response('', 503);
            if (calls == 3) {
              return http.Response('', 429, headers: {'retry-after': '300'});
            }
            return delayed.future;
          }),
        );
        addTearDown(session.dispose);
        await expectLater(session.check(), throwsA(isA<UpdateHttpException>()));
        expect(calls, 1);
        await expectLater(session.check(), throwsA(isA<TimeoutException>()));
        expect(calls, 2);
        delayed.complete(http.Response('', 200));
        expect(session.nextCheckDelay(), Duration.zero);
        await expectLater(session.check(), throwsA(isA<UpdateHttpException>()));
        expect(session.nextCheckDelay().inSeconds, inInclusiveRange(295, 300));
      },
    );
  }
  test(
    'desktop host can rotate signing keys and retire the old primary',
    () async {
      final root = await Directory.systemTemp.createTemp('desktop-rotate-');
      addTearDown(() => root.delete(recursive: true));
      final old = await Ed25519().newKeyPair();
      final next = await Ed25519().newKeyPair();
      final oldKey = base64Encode((await old.extractPublicKey()).bytes);
      final nextKey = base64Encode((await next.extractPublicKey()).bytes);
      final deadline = DateTime.now().toUtc().add(const Duration(days: 1));
      final release = Release(
        sequence: 10,
        mandatoryAfter: deadline,
        app: 'demo',
        channel: 'stable',
        target: 'linux-x64',
        version: '2.0.0',
        installer: await Artifact.fromFile(
          await File('${root.path}/demo.AppImage').writeAsBytes([1, 2]),
        ),
      );
      var wire = await release.sign(old);
      final source = GitHubReleases(
        owner: 'demo',
        repository: 'app',
        manifest: 'feed.json',
      );
      final config = GitHubDesktopFeed(
        app: 'demo',
        target: 'linux-x64',
        directory: root.path,
        source: source,
        publicKey: oldKey,
        additionalPublicKeys: [nextKey],
        revokedPublicKeys: {oldKey},
        minimumSequence: 10,
        prepareToQuit: () async => false,
        quit: () async => fail('Unexpected quit'),
      );
      final session = http.runWithClient(
        () =>
            PlatformUpdates.withDriver(createInstallerDriver('1.0.0', config)),
        () => MockClient(
          (r) async => http.Response(
            r.url == source.api
                ? jsonEncode([
                    {
                      'draft': false,
                      'prerelease': false,
                      'tag_name': '2.0.0',
                      'assets': [
                        {'name': 'feed.json', 'state': 'uploaded'},
                      ],
                    },
                  ])
                : wire,
            200,
          ),
        ),
      );
      addTearDown(session.dispose);
      await expectLater(session.check(), throwsFormatException);
      expect(session.available, isNull);
      wire = await release
          .promote(toChannel: 'stable', toVersion: '2.0.0', nextSequence: 9)
          .sign(next);
      await expectLater(session.check(), throwsFormatException);
      wire = await release.sign(next);
      final offer = (await session.check())!;
      expect(offer.version, '2.0.0');
      expect(offer.mandatoryAfter, deadline);
      expect(offer.mandatory, isFalse);
      wire = await release.sign(old);
      await expectLater(session.check(), throwsFormatException);
      expect(session.available, isNull);
    },
  );

  for (final source in ['https', 'github', 'private']) {
    test(
      'desktop session downloads an authenticated installer ($source)',
      () async {
        final root = await Directory.systemTemp.createTemp('desktop-auth-');
        addTearDown(() => root.delete(recursive: true));
        final key = await Ed25519().newKeyPair();
        final public = base64Encode((await key.extractPublicKey()).bytes);
        final file = await File('${root.path}/demo.AppImage')
            .writeAsBytes([4, 3, 2, 1]);
        final wire = await Release(
          app: 'demo',
          target: 'linux-x64',
          channel: 'stable',
          version: '2.0.0',
          installer: await Artifact.fromFile(file),
        ).sign(key);
        var issued = 0;
        var prepared = 0;
        Future<String> token() async => 'temporary-${++issued}';
        Future<bool> prepare() async {
          prepared++;
          return false;
        }

        Future<void> quit() async => fail('Unexpected quit');
        final desktop = source == 'https'
            ? DesktopFeed(
                url: Uri.https('private.invalid', '/feed.json'),
                accessToken: token,
                app: 'demo',
                target: 'linux-x64',
                directory: root.path,
                publicKey: public,
                prepareToQuit: prepare,
                quit: quit,
              )
            : GitHubDesktopFeed(
                source: GitHubReleases(
                  owner: 'publisher',
                  repository: 'application',
                  manifest: 'feed.json',
                ),
                accessToken: source == 'private' ? token : null,
                app: 'demo',
                target: 'linux-x64',
                directory: root.path,
                publicKey: public,
                prepareToQuit: prepare,
                quit: quit,
              );
        final requests = <(String, String?, bool)>[];
        final session = http.runWithClient(
          () => PlatformUpdates.withDriver(
            createInstallerDriver('1.0.0', desktop),
          ),
          () => MockClient((r) async {
            requests.add((
              r.url.host,
              r.headers['authorization'],
              r.followRedirects,
            ));
            if (r.url.path.endsWith('/releases')) {
              return http.Response(
                jsonEncode([
                  {
                    'draft': false,
                    'prerelease': false,
                    'tag_name': 'v2.0.0',
                    'assets': [
                      {'name': 'feed.json', 'id': 11, 'state': 'uploaded'},
                      {'name': 'demo.AppImage', 'id': 12, 'state': 'uploaded'},
                    ],
                  },
                ]),
                200,
              );
            }
            if (r.url.path.endsWith('feed.json') ||
                r.url.path.endsWith('/11')) {
              return http.Response(wire, 200);
            }
            if (r.url.path.endsWith('/12')) {
              return http.Response(
                '',
                302,
                headers: {
                  'location':
                      'https://release-assets.githubusercontent.com/file',
                },
              );
            }
            return http.Response.bytes(await file.readAsBytes(), 200);
          }),
        );
        addTearDown(session.dispose);
        final offer = (await session.check())!;
        expect(offer.version, '2.0.0');
        expect(await session.apply(expected: offer), isFalse);
        expect(prepared, 1);
        if (source == 'github') {
          expect(issued, 0);
          expect(requests.every((r) => r.$2 == null), isTrue);
          expect(requests.last.$1, 'github.com');
        } else {
          final origin = source == 'private'
              ? 'api.github.com'
              : 'private.invalid';
          expect(issued, source == 'private' ? 5 : 3);
          expect(requests, [
            for (var i = 1; i <= issued; i++)
              (origin, 'Bearer temporary-$i', false),
            if (source == 'private')
              ('release-assets.githubusercontent.com', null, false),
          ]);
        }
      },
    );
  }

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
  test('EXE profiles are explicit and limited to Windows feeds', () {
    GitHubDesktopFeed feed({required WindowsInstaller profile}) =>
        GitHubDesktopFeed(
          app: 'demo',
          target: 'linux-x64',
          directory: 'test',
          publicKey: base64Encode(List.filled(32, 0)),
          source: GitHubReleases(
            owner: 'demo',
            repository: 'app',
            manifest: 'update.json',
          ),
          prepareToQuit: () async => false,
          quit: () async => fail('Unexpected quit'),
          windowsInstaller: profile,
        );
    for (final profile in [WindowsInstaller.inno, WindowsInstaller.nsis]) {
      expect(
        () => createInstallerDriver('1.0.0', feed(profile: profile)),
        throwsArgumentError,
      );
    }
    final config = DesktopFeed(
      app: 'demo',
      target: 'windows-x64',
      directory: 'test',
      url: Uri.https('example.invalid', '/feed.json'),
      publicKey: '',
      prepareToQuit: () async => false,
      quit: () async => fail('Unexpected quit'),
    );
    expect(config.windowsInstaller, WindowsInstaller.interactive);
  });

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
