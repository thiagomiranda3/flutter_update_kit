// CI-only fixture. Install into a new test path without touching a user's
// AppImage. The child receives its own explicit APPIMAGE environment.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void require(bool value, String reason) {
  if (!value) throw StateError(reason);
}

Future<void> main(List<String> args) async {
  if (!Platform.isLinux) throw UnsupportedError('Linux required');
  const app = 'update_kit_example.AppImage';
  if (args.length == 3) {
    final root = await Directory.systemTemp.createTemp('appimage-ci-');
    try {
      final image = await File(p.join(args.first, app))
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
  final first = await Artifact.fromFile(File(p.join(base, app)));
  require(
    (await Artifact.fromFile(current)).digest == first.digest,
    'Wrong base installation',
  );
  final payload = await File(p.join(next, app)).readAsBytes();
  final manifest = await File(p.join(next, 'update.json')).readAsString();
  var transferred = 0;
  final client = MockClient((r) async {
    if (r.url.path == '/update.json') return http.Response(manifest, 200);
    require(r.url.path == '/$app', 'Unexpected file');
    final range = r.headers['Range'];
    if (range == null) {
      transferred += payload.length;
      return http.Response.bytes(payload, 200);
    }
    final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
    final start = int.parse(match[1]!);
    final end = int.parse(match[2]!);
    transferred += end - start + 1;
    return http.Response.bytes(
      payload.sublist(start, end + 1),
      206,
      headers: {'content-range': 'bytes $start-$end/${payload.length}'},
    );
  });
  final kit = UpdateKit(
    app: 'example.desktop',
    target: 'linux-x64',
    channel: 'stable',
    abi: 'installer-only',
    storage: Directory(p.join(root.path, 'state')),
    exclusiveStorage: true,
    current: '1.0.0',
    feed: Uri.https('fixture.invalid', '/update.json'),
    publicKey: public,
    client: client,
    recheckInstallers: true,
  );
  try {
    final offer = (await kit.check())!;
    require(offer.release.version == '2.0.0', 'Expected newer release');
    await kit.download(offer, reuseFrom: current);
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
        'bytes': transferred,
        'full': payload.length,
      }),
    );
  } finally {
    await kit.close();
    client.close();
  }
}
