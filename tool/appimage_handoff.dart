// CI-only installation with a private APPIMAGE and profile. Each pass
// runs three real Flutter versions and reuses only the installed image.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:path/path.dart' as p;

import 'staged_feed.dart';

void require(bool value, String reason) {
  if (!value) throw StateError(reason);
}

Future<void> main(List<String> args) async {
  if (!Platform.isLinux) throw UnsupportedError('Linux required');
  final key = SimplePublicKey(base64Decode(args[1]), type: KeyPairType.ed25519);
  Future<Publication> release(int revision) async {
    final source = await Publication.open(
      File(p.join(args.first, 'export-$revision', 'update.json')),
      key,
    );
    require(
      source.release.version == '$revision.0.0' &&
          source.release.installer?.name ==
              'v$revision.0.0-$revision-update_kit_example.AppImage',
      'Wrong export',
    );
    return source;
  }

  final first = await release(1);
  if (args.length == 2) {
    final root = await Directory.systemTemp.createTemp('appimage-ci-');
    try {
      final image = await File(
        p.join(first.manifest.parent.path, first.release.installer!.name),
      ).copy(p.join(root.path, 'installed.AppImage'));
      require(
        (await Artifact.fromFile(image)).digest ==
            first.release.installer!.digest,
        'Wrong initial AppImage',
      );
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
      ], environment: env).timeout(const Duration(minutes: 6));
      stdout.write(child.stdout);
      stderr.write(child.stderr);
      require(child.exitCode == 0, 'AppImage update failed');
    } finally {
      await root.delete(recursive: true);
    }
    return;
  }
  final root = Directory(args[2]);
  final current = File(p.join(root.path, 'installed.AppImage'));
  require(
    Platform.environment['KIT_FRAME_DIR'] == root.path &&
        Platform.environment['APPIMAGE'] == current.absolute.path &&
        p.isWithin(Directory.systemTemp.absolute.path, root.path) &&
        p.basename(root.path).startsWith('appimage-ci-') &&
        await current.resolveSymbolicLinks() == current.path,
    'Expected a private test installation',
  );
  require(
    (await Artifact.fromFile(current)).digest ==
        first.release.installer!.digest,
    'Wrong base installation',
  );
  Future<void> upgrade(StagedFeed? site) async {
    if (site != null) await site.publish(first);
    for (final revision in [2, 3]) {
      final source = await release(revision);
      await site?.publish(source, interrupt: revision == 2);
      await _install(root, current, source, args[1], revision, site);
    }
  }

  if (Platform.environment['KIT_OFFLINE'] == '1') {
    return HttpOverrides.runZoned(
      () => upgrade(null),
      createHttpClient: (_) => throw StateError('HTTP in offline rehearsal'),
    );
  }
  final site = await StagedFeed.start(root, key);
  try {
    await upgrade(site);
  } finally {
    await site.host.close();
  }
}

Future<void> _install(
  Directory root,
  File current,
  Publication source,
  String public,
  int revision,
  StagedFeed? site,
) async {
  final host = site?.host;
  final drive = host == null ? await root.createTemp('drive-') : null;
  if (drive != null) await source.exportTo(drive);
  final before = host?.bytesServed ?? 0;
  final requests = host?.requests ?? 0;
  final ranges = host?.rangeRequests ?? 0;
  final destinations = <String, int>{};
  final client = host?.client(
    onAttempt: (origin, allowed) {
      destinations.update(origin, (n) => n + 1, ifAbsent: () => 1);
    },
  );
  final from = '${revision - 1}.0.0';
  final to = source.release.version;
  final kit = UpdateKit(
    app: 'example.desktop',
    target: 'linux-x64',
    channel: 'stable',
    abi: 'installer-only',
    storage: Directory(p.join(root.path, 'state')),
    exclusiveStorage: true,
    current: from,
    offlineDirectory: drive,
    feed: host?.feed,
    publicKey: public,
    client: client,
    recheckInstallers: drive == null,
  );
  try {
    final download = Stopwatch()..start();
    final offer = (await kit.check())!;
    require(offer.release.version == to, 'Expected newer release');
    await kit.download(offer, reuseFrom: current);
    download.stop();
    if (drive != null) {
      await drive.rename(p.join(root.path, 'removed-$revision'));
      require(!await drive.exists(), 'Expected disconnected media');
    }
    final restart = Stopwatch()..start();
    await kit.launchInstaller(expected: offer.release);
    final signal = File(
      p.join(root.path, revision == 2 ? 'next-frame' : 'third-frame'),
    );
    for (var i = 0; i < 600 && !await signal.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    require(await signal.readAsString() == to, 'Missing updated Flutter frame');
    restart.stop();
    require(
      (await Artifact.fromFile(current)).digest ==
          offer.release.installer!.digest,
      'Changed installed bytes',
    );
    require(
      !destinations.containsKey('blocked') &&
          (host == null
              ? destinations.isEmpty
              : destinations[host.feed.origin] == host.requests - requests),
      'Unexpected updater destination or unaccounted HTTP request',
    );
    stdout.writeln(
      jsonEncode({
        'destinations': destinations,
        'from': from,
        'to': to,
        'frames': revision,
        'offline': drive != null,
        'httpBodyBytes': (host?.bytesServed ?? 0) - before,
        'requests': (host?.requests ?? 0) - requests,
        'ranges': (host?.rangeRequests ?? 0) - ranges,
        'full': offer.release.installer!.size,
        'checkAndDownloadMs': download.elapsedMilliseconds,
        'handoffToFrameMs': restart.elapsedMilliseconds,
      }),
    );
  } finally {
    await kit.close();
    client?.close();
  }
}
