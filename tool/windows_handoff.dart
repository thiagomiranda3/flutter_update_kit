// Per-user install and signed upgrade on a disposable Windows CI worker.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/desktop.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/platform_updates.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:path/path.dart' as p;

import 'staged_feed.dart';

void require(bool value, String reason) {
  if (!value) throw StateError(reason);
}

Future<void> main(List<String> args) async {
  final env = Platform.environment;
  require(
    Platform.isWindows &&
        env['GITHUB_ACTIONS'] == 'true' &&
        env['RUNNER_ENVIRONMENT'] == 'github-hosted',
    'Use the disposable GitHub Windows fixture',
  );
  const app = 'update_kit_example-setup.exe';
  final [work, public, kind] = args;
  final profile = switch (kind) {
    'inno' => WindowsInstaller.inno,
    'nsis' => WindowsInstaller.nsis,
    _ => throw ArgumentError('Unknown installer profile'),
  };
  final root = Directory(work).absolute;
  require(
    p.isWithin(env['RUNNER_TEMP']!, root.path) &&
        p.basename(root.path).startsWith('$kind.') &&
        p.equals(root.path, env['KIT_FRAME_DIR']!),
    'Use fresh isolated test paths',
  );
  final install = Directory(
    p.join(env['LOCALAPPDATA']!, 'Programs', 'example.desktop'),
  );
  require(!await install.exists(), 'Expected a clean runner');
  final key = SimplePublicKey(base64Decode(public), type: KeyPairType.ed25519);
  Future<Publication> release(int v) async {
    final source = await Publication.open(
      File(p.join(root.path, 'export-$v', 'update.json')),
      key,
    );
    require(
      source.release.version == '$v.0.0' &&
          source.release.installer?.name == 'v$v.0.0-$v-$app',
      'Wrong release',
    );
    await source.verifyFiles();
    return source;
  }

  final first = await release(1);
  final original = File(
    p.join(first.manifest.parent.path, first.release.installer!.name),
  );
  final setup = await Process.run(original.absolute.path, [
    if (profile == WindowsInstaller.nsis)
      '/S'
    else ...[
      '/SILENT',
      '/NORESTART',
    ],
  ]).timeout(const Duration(minutes: 2));
  require(setup.exitCode == 0, 'Initial installation failed');
  final runner = File(p.join(install.path, 'update_kit_example.exe'));
  final frame = File(p.join(root.path, 'first-frame'));

  require(!await frame.exists(), 'Unexpected frame before launch');
  final run = await Process.run(
    runner.path,
    [],
    environment: {'KIT_FRAME_DIR': root.path},
  ).timeout(const Duration(minutes: 1));
  require(
    run.exitCode == 0 && await frame.readAsString() == '1.0.0',
    'Missing original Flutter frame',
  );
  final code = File(p.join(install.path, 'data', 'app.so'));
  Future<Artifact> expected(int v) =>
      Artifact.fromFile(File(p.join(root.path, 'code-$v.so')));
  var previous = await Artifact.fromFile(code);
  require(previous.digest == (await expected(1)).digest, 'Wrong original AOT');
  final site = await StagedFeed.start(root, key);
  try {
    await site.publish(first);
    var reuse = original;
    for (final v in [2, 3]) {
      final source = await release(v);
      await site.publish(source, interrupt: v == 2);
      final from = '${v - 1}.0.0';
      final to = source.release.version;
      final signal = File(
        p.join(root.path, v == 2 ? 'next-frame' : 'third-frame'),
      );
      require(!await signal.exists(), 'Premature frame');
      final host = site.host;
      final bytes = host.bytesServed;
      final requests = host.requests;
      final ranges = host.rangeRequests;
      final client = host.client();
      final kit = UpdateKit(
        app: 'example.desktop',
        target: 'windows-x64',
        channel: 'stable',
        abi: 'installer-only',
        storage: Directory(p.join(root.path, 'state')),
        exclusiveStorage: true,
        current: from,
        feed: host.feed,
        publicKey: public,
        client: client,
        recheckInstallers: true,
      );
      var saves = 0;
      var exits = 0;
      final session = FlutterUpdateKit.setup(
        version: from,
        checkOnStart: false,
        updates: PlatformUpdates.withDriver(
          InstallerDriver(
            AutoUpdater(
              kit,
              windowsInstaller: profile,
              autoDownload: false,
              prepareToQuit: () async => ++saves == 1,
              quit: () async {
                exits++;
              },
            ),
            reuseFrom: reuse,
          ),
        ),
      );
      try {
        final offer = (await session.check())!;
        require(offer.version == to, 'Expected newer release');
        require(saves == 0 && exits == 0, 'Premature handoff');
        // A single host approval drives download, revalidation and handoff.
        require(await session.apply(expected: offer), 'Handoff declined');
        require(saves == 1 && exits == 1, 'Expected one save and one exit');
        for (var i = 0; i < 900 && !await signal.exists(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        require(
          await signal.readAsString() == to,
          'Missing updated Flutter frame',
        );
        final current = await Artifact.fromFile(code);

        require(
          current.digest != previous.digest &&
              current.digest == (await expected(v)).digest,
          'Wrong installed AOT code',
        );
        previous = current;
        stdout.writeln(
          jsonEncode({
            'from': from,
            'to': to,
            'frames': v,
            'saves': saves,
            'exits': exits,
            'installer': kind,
            'bytes': host.bytesServed - bytes,
            'requests': host.requests - requests,
            'ranges': host.rangeRequests - ranges,
            'full': source.release.installer!.size,
          }),
        );
      } finally {
        await session.close();
        client.close();
      }
      reuse = File(
        p.join(source.manifest.parent.path, source.release.installer!.name),
      );
    }
  } finally {
    await site.host.close();
  }
}
