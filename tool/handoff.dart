// Exercise the actual handoff with an inert executable in a private temp
// directory. Never pass the user's APPIMAGE path to the installation test.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/preflight.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  if (!Platform.isLinux && !Platform.isWindows) return;
  if (args.length == 1) {
    final dir = await Directory.systemTemp.createTemp('kit-handoff-');
    try {
      final image = File(p.join(dir.path, 'old.AppImage'));
      await image.writeAsString('old');
      if (Platform.isLinux && p.extension(args.single) == '.AppImage') {
        final mode = await Process.run('/bin/chmod', ['750', image.path]);
        if (mode.exitCode != 0) throw StateError('Cannot prepare old mode');
      }
      final package =
          Platform.isLinux &&
          ['.deb', '.rpm'].contains(p.extension(args.single));
      final profile = Platform.environment['KIT_PACKAGE_PROFILE'];
      if (package &&
          (profile == null ||
              !File(p.join(profile, 'receive.py')).existsSync())) {
        throw StateError(
          'Run Linux package tests with verify_linux_packages.py',
        );
      }
      final result = await Process.run(
        Platform.resolvedExecutable,
        [
          Platform.script.toFilePath(),
          p.absolute(args.single),
          dir.absolute.path,
        ],
        environment: {
          'KIT_TEST_DIR': dir.absolute.path,
          'APPIMAGE': image.absolute.path,
          if (package && profile != null) ...{
            'HOME': profile,
            'XDG_DATA_HOME': p.join(profile, 'data'),
            'XDG_CONFIG_HOME': p.join(profile, 'config'),
            'XDG_CACHE_HOME': p.join(profile, 'cache'),
            'XDG_CURRENT_DESKTOP': 'GNOME',
            'KIT_PACKAGE_SOURCE': p.absolute(args.single),
          },
        },
      );
      stdout.write(result.stdout);
      stderr.write(result.stderr);
      if (result.exitCode != 0) throw StateError('Handoff failed');
    } finally {
      await dir.delete(recursive: true);
    }
    return;
  }
  final root = Directory(args[1]);
  final file = File(args[0]);
  if (Platform.environment['KIT_TEST_DIR'] != root.path ||
      Platform.environment['APPIMAGE'] != p.join(root.path, 'old.AppImage') ||
      !p.isWithin(Directory.systemTemp.absolute.path, root.path)) {
    throw StateError('Expected private test paths');
  }
  final exit = Platform.environment['KIT_TEST_EXIT'];
  if (exit != null &&
      (!['explicit', 'onQuit'].contains(exit) ||
          p.basename(file.path) !=
              (Platform.isWindows ? 'probe.exe' : 'probe.AppImage'))) {
    throw StateError('Only use no-relaunch checks with the native fixture');
  }
  final key = await Ed25519().newKeyPair();
  final target = Platform.isWindows ? 'windows-x64' : 'linux-x64';
  final asset = await Artifact.fromFile(file);
  final envelope = await Release(
    app: 'fixture',
    channel: 'stable',
    target: target,
    version: '2.0.0',
    installer: asset,
  ).sign(key);
  final contender = args.length == 3 && args.last == '--contend';
  var payloads = 0;
  final client = MockClient((request) async {
    if (contender) throw StateError('A second updater contacted the feed');
    if (request.url.path == '/feed.json') return http.Response(envelope, 200);
    payloads++;
    return http.Response.bytes(await file.readAsBytes(), 200);
  });
  final broken = Platform.isLinux && p.basename(file.path) == 'broken.AppImage';
  final extension = p.extension(file.path);
  final package = Platform.isLinux && ['.rpm', '.deb'].contains(extension);
  var allowIdentity = false;
  Future<bool> checkPackage(String path, String version) async {
    if (version != '2.0.0') throw StateError('Missing signed package version');
    final identity = await linuxPackageIdentity(File(path));
    final expected = (
      name: 'kit-fixture',
      version: extension == '.rpm' ? '$version-1' : version,
      architecture: Platform.environment['KIT_PACKAGE_ARCH']!,
    );
    if (identity != expected) {
      throw StateError('Expected $expected, read $identity');
    }
    return identity?.name == (allowIdentity ? 'kit-fixture' : 'other-app');
  }

  const reserve = 4096;
  var free = asset.size + reserve + 2;
  final kit = UpdateKit(
    verifyPackage: package ? checkPackage : null,
    reserveBytes: broken ? reserve : 0,
    freeBytes: broken ? (_) async => free : null,
    app: 'fixture',
    channel: 'stable',
    target: target,
    current: '1.0.0',
    abi: 'fixture',
    feed: Uri.parse('https://updates.invalid/feed.json'),
    storage: root,
    exclusiveStorage: true,
    publicKey: base64Encode((await key.extractPublicKey()).bytes),
    client: client,
    recheckInstallers: true,
  );
  try {
    if (contender) {
      try {
        await kit.check();
        throw StateError('A second updater entered the storage area');
      } on UpdateStorageBusy {
        stdout.writeln('busy');
        return;
      }
    }
    final order = <String>[];
    final profile = exit != null && Platform.isWindows
        ? (exit == 'explicit' ? WindowsInstaller.inno : WindowsInstaller.nsis)
        : switch (p.basename(file.path)) {
            'inno.exe' => WindowsInstaller.inno,
            'nsis.exe' => WindowsInstaller.nsis,
            _ => WindowsInstaller.interactive,
          };
    late final AutoUpdater updater;
    updater = AutoUpdater(
      kit,
      windowsInstaller: profile,
      autoInstallOnAppQuit: exit == 'onQuit',
      prepareToQuit: () async {
        if (exit == null &&
            p.basename(file.path) ==
                (Platform.isWindows ? 'probe.exe' : 'probe.AppImage')) {
          final result = await Process.run(Platform.resolvedExecutable, [
            Platform.script.toFilePath(),
            file.path,
            root.path,
            '--contend',
          ]).timeout(const Duration(seconds: 45));
          if (result.exitCode != 0 ||
              !result.stdout.toString().trim().endsWith('busy') ||
              payloads != 1) {
            throw StateError(
              'Competing updater was not blocked before installer approval',
            );
          }
          stdout.writeln(
            'Blocked a competing process before handoff after one payload transfer',
          );
        }
        order.add('flush');
        return true;
      },
      quit: () async {
        if (!await updater.onExitRequested()) {
          throw StateError('Recursive guard blocked approved exit');
        }
        order.add('quit');
      },
    );
    final offer = (await updater.checkForUpdates())!;
    if (package) {
      final list = await File(p.join(root.path, 'list$extension'))
          .writeAsString('${file.path}\n');
      if (await linuxPackageIdentity(list) != null) {
        throw StateError('Expected rejection of a package list');
      }
      try {
        await kit.launchInstaller(expected: offer.release);
        throw StateError('Unexpected handoff for a different app');
      } on FormatException catch (error) {
        if (!error.message.contains('package policy')) rethrow;
      }
      allowIdentity = true;
      stdout.writeln(
        'Verified $extension metadata and rejected the wrong application',
      );
    }
    if (broken) {
      final image = File(Platform.environment['APPIMAGE']!);
      try {
        await kit.launchInstaller(expected: offer.release);
        throw StateError('Expected insufficient backup space');
      } on UpdateSpaceException catch (error) {
        if (error.phase != UpdateSpacePhase.appImageBackup ||
            error.reserveBytes != reserve ||
            error.availableBytes != free ||
            error.requiredBytes != asset.size + 3 ||
            await image.readAsString() != 'old' ||
            (await image.stat()).modeString() != 'rwxr-x---') {
          rethrow;
        }
      }
      stdout.writeln('Verified one-byte AppImage backup shortage');
      free++;
      try {
        await updater.quitAndInstall(expected: offer.release);
        throw StateError('An unlaunchable AppImage was accepted');
      } on ProcessException catch (error) {
        if (error.executable != image.path) rethrow;
      }
      final leftovers = await root
          .list()
          .where((entry) => p.basename(entry.path).startsWith('.update-'))
          .length;
      if (order.join(',') != 'flush' ||
          await image.readAsString() != 'old' ||
          (await image.stat()).modeString() != 'rwxr-x---' ||
          leftovers != 0 ||
          (await kit.pendingInstaller())?.version != '2.0.0') {
        throw StateError('AppImage rollback did not restore the previous file');
      }
      stdout.writeln(
        'Verified AppImage launch failure rollback and permissions',
      );
      return;
    }
    final decisions = await Future.wait([
      for (var i = 0; i < 2; i++)
        if (exit == 'onQuit')
          updater.onExitRequested()
        else
          updater.quitAndInstall(
            expected: offer.release,
            restart: exit == null,
          ),
    ]);
    if (decisions.contains(false) ||
        order.join(',') != (exit == 'onQuit' ? 'flush' : 'flush,quit')) {
      throw StateError('Incorrect exit order');
    }
    final signal = File(p.join(root.path, 'started'));
    if (exit != null && Platform.isLinux) {
      final installed = await Artifact.fromFile(
        File(Platform.environment['APPIMAGE']!),
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      if (installed.digest != asset.digest || await signal.exists()) {
        throw StateError(
          'AppImage was not replaced or unexpectedly relaunched',
        );
      }
      stdout.writeln('Verified AppImage replacement without relaunch ($exit)');
      return;
    }
    for (int i = 0; i < 150 && !await signal.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final expected = exit == null
        ? (package ? asset.digest : 'ok')
        : jsonEncode(
            profile == WindowsInstaller.inno
                ? ['/SILENT', '/NORESTART']
                : ['/S', '--updated'],
          );
    if (await signal.readAsString() != expected) {
      throw StateError('No launch signal');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    stdout.writeln(
      'Verified native handoff on $target for ${p.extension(file.path)}',
    );
  } finally {
    await kit.close();
    client.close();
  }
}
