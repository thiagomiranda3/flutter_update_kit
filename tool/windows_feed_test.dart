// Windows CI only. The workflow builds a harmless per-user installer and
// passes an empty temporary signal directory for one selected profile.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart'
    show Artifact, Release;
import 'package:flutter_update_kit/platform_updates.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void main() {
  test('shared Windows feed launches the approved installer profile', () async {
    final root = Directory(Platform.environment['KIT_TEST_DIR']!).absolute;
    // Flutter may set a private TEMP for flutter_tester. Both processes
    // receive the Actions runner's own explicit scratch root.
    final scratch = Directory(Platform.environment['RUNNER_TEMP']!);
    expect(
      p.equals(
        await scratch.resolveSymbolicLinks(),
        p.dirname(await root.resolveSymbolicLinks()),
      ),
      isTrue,
    );
    expect(
      await FileSystemEntity.type(root.path, followLinks: false),
      FileSystemEntityType.directory,
    );
    expect(await root.list().isEmpty, isTrue);
    final profile = WindowsInstaller.values.byName(
      Platform.environment['KIT_TEST_PROFILE']!,
    );
    expect(profile, isNot(WindowsInstaller.interactive));
    final file = File(
      p.join(Platform.environment['GITHUB_WORKSPACE']!, '${profile.name}.exe'),
    );
    final key = await Ed25519().newKeyPair();
    final wire = await Release(
      app: 'fixture',
      channel: 'stable',
      target: 'windows-x64',
      version: '2.0.0',
      installer: await Artifact.fromFile(file),
    ).sign(key);
    final steps = <String>[];
    final config = DesktopFeed(
      url: Uri.https('example.invalid', '/feed.json'),
      app: 'fixture',
      target: 'windows-x64',
      publicKey: base64Encode((await key.extractPublicKey()).bytes),
      directory: root.path,
      windowsInstaller: profile,
      prepareToQuit: () async {
        steps.add('save');
        return true;
      },
      verifyInstaller: (_) async {
        steps.add('verify');
        return true;
      },
      quit: () async => steps.add('quit'),
    );
    final session = http.runWithClient(
      () => PlatformUpdates(version: '1.0.0', desktop: config),
      () => MockClient((request) async {
        steps.add(request.url.pathSegments.last);
        return request.url == config.url
            ? http.Response(wire, 200)
            : http.Response.bytes(await file.readAsBytes(), 200);
      }),
    );
    addTearDown(session.dispose);
    final offer = (await session.check())!;
    expect(await session.apply(expected: offer), isTrue);
    expect(steps, [
      'feed.json',
      'feed.json',
      p.basename(file.path),
      'save',
      'verify',
      'feed.json',
      'quit',
    ]);
    final signal = File(p.join(root.path, 'started'));
    for (var attempt = 0; attempt < 150; attempt++) {
      if (await signal.exists() && await signal.readAsString() == 'ok') return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    fail('The approved installer did not launch the test application');
  }, skip: !Platform.isWindows);
}
