// CI-only fixture. Install into a new test path without touching a user's
// AppImage. The child receives its own explicit APPIMAGE environment.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:path/path.dart' as p;

import 'fixture_feed.dart';

void require(bool value, String reason) {
  if (!value) throw StateError(reason);
}

Future<void> main(List<String> args) async {
  if (!Platform.isLinux) throw UnsupportedError('Linux required');
  const original = 'v1.0.0-1-update_kit_example.AppImage';
  const app = 'v2.0.0-2-update_kit_example.AppImage';
  if (args.length == 3) {
    final root = await Directory.systemTemp.createTemp('appimage-ci-');
    try {
      final image = await File(p.join(args.first, original))
          .copy(p.join(root.path, 'installed.AppImage'));
      final env = {
        'APPIMAGE_EXTRACT_AND_RUN': '1',
        'KIT_FRAME_DIR': root.path,
        'APPIMAGE': image.absolute.path,
      };
      final start = await Process.run(
        image.path,
        [],
        environment: env,
      ).timeout(const Duration(seconds: 60));
      if (start.exitCode != 0) {
        stderr.writeln(start.stderr);
        throw StateError('Initial AppImage did not run');
      }
      require(
        await File(p.join(root.path, 'first-frame')).readAsString() == '1.0.0',
        'Missing original frame',
      );
      final child = await Process.run(Platform.resolvedExecutable, [
        Platform.script.toFilePath(),
        ...args,
        root.path,
      ], environment: env).timeout(const Duration(minutes: 3));
      stdout.write(child.stdout);
      stderr.write(child.stderr);
      require(child.exitCode == 0, 'AppImage update failed');
    } finally {
      await root.delete(recursive: true);
    }
    return;
  }
  final [base, next, public, dir] = args;
  final root = Directory(dir);
  final current = File(p.join(root.path, 'installed.AppImage'));
  require(
    Platform.environment['KIT_FRAME_DIR'] == dir &&
        Platform.environment['APPIMAGE'] == current.absolute.path &&
        p.isWithin(Directory.systemTemp.absolute.path, root.path) &&
        p.basename(root.path).startsWith('appimage-ci-') &&
        await current.resolveSymbolicLinks() == current.path,
    'Expected a private test installation',
  );
  final first = await Artifact.fromFile(File(p.join(base, original)));
  require(
    (await Artifact.fromFile(current)).digest == first.digest,
    'Wrong base installation',
  );
  final offline = Platform.environment['KIT_OFFLINE'] == '1';
  final feed = offline ? null : await FixtureFeed.open(next, app);
  final drive = await root.createTemp('drive-');
  if (offline) {
    for (final name in ['update.json', app]) {
      await File(p.join(next, name)).copy(p.join(drive.path, name));
    }
  }
  final kit = UpdateKit(
    app: 'example.desktop',
    target: 'linux-x64',
    channel: 'stable',
    abi: 'installer-only',
    storage: Directory(p.join(root.path, 'state')),
    exclusiveStorage: true,
    current: '1.0.0',
    offlineDirectory: offline ? drive : null,
    feed: offline ? null : Uri.https('fixture.invalid', '/update.json'),
    publicKey: public,
    client: feed?.client,
    recheckInstallers: !offline,
  );
  try {
    final offer = (await kit.check())!;
    require(offer.release.version == '2.0.0', 'Expected newer release');
    await kit.download(offer, reuseFrom: current);
    if (offline) {
      await drive.rename(p.join(root.path, 'removed'));
      require(!await drive.exists(), 'Expected disconnected media');
    }
    await kit.launchInstaller(expected: offer.release);
    require(
      (await Artifact.fromFile(current)).digest ==
          offer.release.installer!.digest,
      'Changed installed bytes',
    );
    final signal = File(p.join(dir, 'next-frame'));
    for (var i = 0; i < 600 && !await signal.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    require(
      await signal.readAsString() == '2.0.0',
      'Missing updated Flutter frame',
    );
    stdout.writeln(
      jsonEncode({
        'from': '1.0.0',
        'to': '2.0.0',
        'frames': 2,
        'offline': offline,
        if (feed != null) 'bytes': feed.transferred,
        'full': offer.release.installer!.size,
      }),
    );
  } finally {
    await kit.close();
    feed?.client.close();
  }
}
