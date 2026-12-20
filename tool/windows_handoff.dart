// Per-user install and signed upgrade on a disposable Windows CI worker.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_update_kit/desktop.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/platform_updates.dart';
import 'package:path/path.dart' as p;

import 'fixture_feed.dart';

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
  final [base, next, public, kind] = args;
  final profile = switch (kind) {
    'inno' => WindowsInstaller.inno,
    'nsis' => WindowsInstaller.nsis,
    _ => throw ArgumentError('Unknown installer profile'),
  };
  final root = Directory(base).absolute.parent;
  require(
    p.isWithin(env['RUNNER_TEMP']!, root.path) &&
        p.basename(root.path).startsWith('$kind.') &&
        p.equals(root.path, Directory(next).absolute.parent.path),
    'Use fresh isolated test paths',
  );
  final install = Directory(
    p.join(env['LOCALAPPDATA']!, 'Programs', 'example.desktop'),
  );
  require(!await install.exists(), 'Expected a clean runner');
  final original = File(p.join(base, app));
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
  final signal = File(p.join(root.path, 'next-frame'));
  require(
    !await frame.exists() && !await signal.exists(),
    'Unexpected frame before launch',
  );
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
  final previous = await Artifact.fromFile(code);
  final feed = await FixtureFeed.open(next, app);
  final kit = UpdateKit(
    app: 'example.desktop',
    target: 'windows-x64',
    channel: 'stable',
    abi: 'installer-only',
    storage: Directory(p.join(root.path, 'state')),
    exclusiveStorage: true,
    current: '1.0.0',
    feed: Uri.https('fixture.invalid', '/update.json'),
    publicKey: public,
    client: feed.client,
    recheckInstallers: true,
  );
  var saves = 0;
  var exits = 0;
  final session = FlutterUpdateKit.setup(
    version: '1.0.0',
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
        reuseFrom: original,
      ),
    ),
  );
  try {
    final offer = (await session.check())!;
    require(offer.version == '2.0.0', 'Expected newer release');
    require(saves == 0 && exits == 0, 'Premature handoff');
    // A single host approval drives download, revalidation and handoff.
    require(await session.apply(expected: offer), 'Handoff declined');
    require(saves == 1 && exits == 1, 'Expected one save and one exit');
    for (var i = 0; i < 900 && !await signal.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    require(
      await signal.readAsString() == '2.0.0',
      'Missing updated Flutter frame',
    );
    final current = await Artifact.fromFile(code);
    final expected = await Artifact.fromFile(
      File('example/build/windows/x64/runner/Release/data/app.so'),
    );
    require(
      current.digest != previous.digest && current.digest == expected.digest,
      'Wrong installed AOT code',
    );
    stdout.writeln(
      jsonEncode({
        'from': '1.0.0',
        'to': '2.0.0',
        'frames': 2,
        'saves': saves,
        'exits': exits,
        'installer': kind,
        'bytes': feed.transferred,
        'full': feed.payload.length,
      }),
    );
  } finally {
    await session.close();
    feed.client.close();
  }
}
