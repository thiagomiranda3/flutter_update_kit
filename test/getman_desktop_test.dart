// The Getman dev publisher (96a01116) and its pinned kit (1372afe) signed
// these fixtures under a disposable key. Reproduce with sign_desktop.dart,
// tag v1.14.0 and each expected filename containing 2 MiB of ASCII g followed
// by "fixture <target>". No executable or signing seed is required at test time.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/platform_updates.dart';
import 'package:flutter_update_kit/src/native_driver.dart'
    show createInstallerDriver;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final target in ['linux-x64', 'windows-x64']) {
    for (final ignoredRange in [true, false]) {
      test(
        'Getman pinned publisher to current desktop adapter on $target, ignoredRange=$ignoredRange',
        () async {
          final temp = await Directory.systemTemp.createTemp('getman-feed-');
          addTearDown(() => temp.delete(recursive: true));
          const folder = 'test/fixtures/getman';
          const size = 2 * 1024 * 1024;
          final name = target == 'linux-x64'
              ? 'getman-v1.14.0-linux-x86_64.AppImage'
              : 'getman-1.14.0-windows-x64-setup.exe';
          final manifest = 'stable-$target.json';
          final wire = await File('$folder/$manifest').readAsBytes();
          final public = (await File(
            '$folder/public.txt',
          ).readAsString()).trim();
          final bytes = utf8.encode('fixture $target');
          final previous = await File('${temp.path}/previous')
              .writeAsBytes(Uint8List(size)..fillRange(0, size, 103));
          final release = await Release.verify(
            utf8.decode(wire),
            SimplePublicKey(base64Decode(public), type: KeyPairType.ed25519),
          );
          final estimate = await release.installer!.estimateTransfer(
            reuseFrom: previous,
          );
          expect(estimate.differential, isTrue);
          final source = GitHubReleases(
            owner: 'thiagomiranda3',
            repository: 'Getman',
            manifest: manifest,
          );
          var verify = false;
          final policies = <String>[];
          var saves = 0;
          var reads = 0;
          var checks = 0;
          final config = GitHubDesktopFeed(
            app: 'getman',
            source: source,
            target: target,
            publicKey: public,
            directory: temp.path,
            previousInstaller: previous.path,
            previewDownload: !ignoredRange,
            confirmLargerDownload: ignoredRange,
            prepareToQuit: () async {
              saves++;
              return verify;
            },
            verifyInstaller: (path) async {
              policies.add('trust');
              return true;
            },
            verifyPackage: (path, version) async {
              expect(File(path).isAbsolute, isTrue);
              policies.add(version);
              return false;
            },
            quit: () async => fail('Unexpected quit'),
          );
          PlatformUpdates open() => http.runWithClient(
            () => PlatformUpdates.withDriver(
              createInstallerDriver('1.13.0', config),
            ),
            () => MockClient((request) async {
              if (request.url == source.api) {
                checks++;
                return http.Response(
                  jsonEncode([
                    {
                      'tag_name': 'v1.14.0',
                      'draft': false,
                      'prerelease': false,
                      'assets': [
                        for (final path in [manifest, name])
                          {'name': path, 'state': 'uploaded'},
                      ],
                    },
                  ]),
                  200,
                );
              }
              const base =
                  'https://github.com/thiagomiranda3/Getman/releases/download/v1.14.0/';
              if (request.url.toString() == '$base$manifest') {
                return http.Response.bytes(wire, 200);
              }
              expect(request.url.toString(), '$base$name');
              final end = size + bytes.length - 1;
              reads++;
              if (ignoredRange) {
                expect(
                  request.headers['range'],
                  reads == 1 ? 'bytes=$size-$end' : null,
                );
                final full = Uint8List(size + bytes.length)
                  ..fillRange(0, size, 103)
                  ..setRange(size, size + bytes.length, bytes);
                return http.Response.bytes(full, 200);
              }
              expect(request.headers['range'], 'bytes=$size-$end');
              return http.Response.bytes(
                bytes,
                206,
                headers: {'content-range': 'bytes $size-$end/${end + 1}'},
              );
            }),
          );
          final first = open();
          try {
            final offer = (await first.check())!;
            expect(offer.version, '1.14.0');
            expect(offer.phase, 'idle');
            expect(offer.totalBytes, size + bytes.length);
            expect(offer.estimatedDownloadBytes, bytes.length);
            expect(offer.downloadedBytes, 0);
            expect(reads, 0);
            expect(offer.requiresFullDownload, isFalse);
            expect(await first.apply(expected: offer), isFalse);
            if (ignoredRange) {
              expect(first.available, isNull);
              expect(saves, 0);
              expect(reads, 1);
              await expectLater(first.apply(expected: offer), throwsStateError);
              final revised = (await first.check())!;
              expect(revised.requiresFullDownload, isTrue);
              expect(revised.estimatedDownloadBytes, size + bytes.length);
              expect(revised.phase, 'idle');
              await expectLater(first.apply(expected: offer), throwsStateError);
              expect(reads, 1);
              expect(first.supportsStaging, isTrue);
              final staged = first.stage(expected: revised);
              expect(first.stage(expected: revised), same(staged));
              await expectLater(
                first.apply(expected: revised),
                throwsStateError,
              );
              expect(await staged, isTrue);
              expect(first.available, isNull);
              await expectLater(
                first.apply(expected: revised),
                throwsStateError,
              );
              expect(saves, 0);
              expect(reads, 2);
            }
          } finally {
            await first.close();
          }
          final second = open();
          addTearDown(second.close);
          final restored = (await second.check())!;
          expect(restored.phase, 'ready');
          expect(restored.estimatedDownloadBytes, isNull);
          expect(restored.downloadedBytes, restored.totalBytes);
          await expectLater(second.stage(expected: restored), throwsStateError);
          expect(await second.apply(expected: restored), isFalse);
          expect(restored.requiresFullDownload, isFalse);
          expect(checks, ignoredRange ? 5 : 3);
          expect(saves, ignoredRange ? 1 : 2);
          expect(reads, ignoredRange ? 2 : 1);
          expect(policies, isEmpty);
          verify = true;
          await expectLater(
            second.apply(expected: restored),
            throwsFormatException,
          );
          expect(policies, ['trust', '1.14.0']);
          expect(estimate.requests, 1);
          expect(estimate.bytes, bytes.length);
        },
      );
    }
  }
}
