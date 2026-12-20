// Offline project parsing and runtime projection of bundled public settings.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/setup.dart';
import 'package:flutter_update_kit/src/project_config.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late File file;
  final key = base64Encode(List.filled(32, 7));
  final common =
      'schema: 1\napp: example.demo\ntarget: linux-x64\npublicKey: $key\n';
  const feed = 'feed: https://example.invalid/stable/update.json\n';
  setUp(() async {
    root = await Directory.systemTemp.createTemp('kit-project');
    file = File(p.join(root.path, 'update_kit.yaml'));
    await File(p.join(root.path, 'pubspec.yaml'))
        .writeAsString('name: demo\nversion: 2.0.0+15\n');
  });
  tearDown(() => root.delete(recursive: true));

  DesktopConfig parse(String value) => DesktopConfig.parse(
    value,
    installedVersion: '2.0.0+15',
    app: 'example.demo',
    target: 'linux-x64',
  );
  test(
    'init rejects wrong targets and never overwrites settings or keys',
    () async {
      const url = 'https://example.invalid/update.json';
      final private = await File(p.join(root.path, 'private.key'))
          .writeAsString('unchanged');
      Future<void> init(String target) =>
          initProject(root, 'example.demo', target, url, key);
      await expectLater(init('linux-x64'), throwsFormatException);
      expect(file.existsSync(), isFalse);
      await Directory(p.join(root.path, 'linux')).create();
      await expectLater(init('windows-x64'), throwsFormatException);
      await expectLater(
        initProject(
          root,
          'example.demo',
          'linux-x64',
          'http://example.invalid/update.json',
          key,
        ),
        throwsFormatException,
      );
      expect(file.existsSync(), isFalse);
      await init('linux-x64');
      final project = await readProject(file);
      expect(project.runtime.version, '2.0.0+15');
      expect(project.runtime.app, 'example.demo');
      expect(project.runtime.target, 'linux-x64');
      final changed = '${await file.readAsString()}# preserved';
      await file.writeAsString(changed);
      await expectLater(init('linux-x64'), throwsFormatException);
      expect(await file.readAsString(), changed);
      expect(await private.readAsString(), 'unchanged');
    },
  );

  test('Windows packaging is selected at build time and relaunch is host-owned', () async {
    await file.writeAsString(
      '${common.replaceFirst('linux-x64', 'windows-x64')}${feed}build: {format: nsis, out: dist}',
    );
    expect((await readProject(file)).build['format'], 'nsis');
    final input = '$common${feed}build: {format: inno, out: dist}';
    for (final target in ['windows-arm64', 'linux-x64']) {
      await file.writeAsString(input.replaceFirst('linux-x64', target));
      await expectLater(readProject(file), throwsFormatException);
    }
    await file.writeAsString(input.replaceFirst('linux-x64', 'windows-x64'));
    final config = (await readProject(file)).runtime;
    expect(jsonEncode(config), isNot(contains('inno')));
    final desktop = config.desktop(
      directory: root.path,
      prepareToQuit: () async => true,
      quit: () async {},
      windowsInstaller: WindowsInstaller.inno,
    );
    expect(desktop.windowsInstaller, WindowsInstaller.inno);
  });

  test(
    'map strategy is local, bounded and only enabled for compatible builds',
    () async {
      Future<UpdateProject> load(String options) async {
        await file.writeAsString(
          '$common${feed}build: {format: appimage, out: dist, $options}',
        );
        return readProject(file);
      }

      for (final invalid in [
        'disableInstallerMap: yes',
        'disableInstallerMap: true, fastCdc: true',
        'disableInstallerMap: true, autoMapFrom: old.AppImage',
        'mapRequestCostBytes: 20',
        'autoMapFrom: old.AppImage, mapRequestCostBytes: -1',
        'autoMapFrom: old.AppImage, mapRequestCostBytes: 1073741825',
      ]) {
        await expectLater(load(invalid), throwsFormatException);
      }
      expect(
        (await load('disableInstallerMap: true')).build['disableInstallerMap'],
        isTrue,
      );
      final size = await load(
        'autoMapFrom: old.AppImage, mapRequestCostBytes: 0',
      );
      expect(size.build['mapRequestCostBytes'], 0);
      expect(jsonEncode(size.runtime), isNot(contains('mapRequestCostBytes')));
    },
  );
  test('generated AppImage settings require one matching target and output', () async {
    await file.writeAsString(
      '$common${feed}build: {format: appimage, out: dist, autoMapFrom: previous.AppImage}',
    );
    final project = await readProject(file);
    expect(project.build['out'], p.join(root.path, 'dist'));
    expect(
      project.build['autoMapFrom'],
      p.join(root.path, 'previous.AppImage'),
    );
    expect(jsonEncode(project.runtime), isNot(contains('previous.AppImage')));
    for (final config in [
      'format: appimage',
      'format: appimage, out: dist, installer: file.AppImage',
      'format: appimage, out: dist, base: source',
      'format: invalid, out: dist',
    ]) {
      await file.writeAsString('$common${feed}build: {$config}');
      await expectLater(readProject(file), throwsFormatException);
    }
  });
  for (final github in [true, false]) {
    test(
      'public runtime matches the offline project, github=$github',
      () async {
        const repo =
            'github:\n  owner: flutter\n  repository: demo\n  maxPages: 2\n';
        await file.writeAsString('''$common${github ? repo : feed}build:
  base: old
  next: new
  installer: demo.AppImage
  out: dist
  abi: code-v2
  sequence: 7
  baseline: 1.0.0
  notes: private-preview-text
  aotBuild:
    installed: local/private-base
    updated: local/private-updated
    entry: demo
    adaptive: true
''');
        final project = await readProject(file);
        expect(project.build['base'], p.join(root.path, 'old'));
        expect(
          project.build['aotBuild']['installed'],
          p.join(root.path, 'local', 'private-base'),
        );
        expect(project.build['version'], '2.0.0');
        expect(project.build['channel'], 'stable');
        final json = jsonEncode(project.runtime);
        expect(json, isNot(contains('private')));
        expect(json, isNot(contains('build')));
        expect(json, isNot(contains('dist')));
        final config = parse(json);
        expect(config.version, '2.0.0+15');
        final desktop = config.desktop(
          directory: root.path,
          prepareToQuit: () async => false,
          quit: () async {},
        );
        expect(desktop.windowsInstaller, WindowsInstaller.interactive);
        expect(desktop.publicKey, key);
        expect(desktop.channel, 'stable');
        expect(desktop.accessToken, isNull);
        if (github) {
          expect((desktop as GitHubDesktopFeed).source.maxPages, 2);
          expect(desktop.url.host, 'api.github.com');
        } else {
          expect(desktop.url.host, 'example.invalid');
        }
        for (final field in ['version', 'app', 'target', 'secret']) {
          final changed = {
            ...config.toJson(),
            field: field == 'version'
                ? '2.0.0+16'
                : field == 'target'
                ? 'linux-arm64'
                : 'other',
          };
          expect(() => parse(jsonEncode(changed)), throwsFormatException);
        }
      },
    );
  }
  for (final source in [feed, 'github: {owner: example, repository: demo}\n']) {
    test(
      'checked policy survives projection and local overrides for ${source.split(':').first}',
      () async {
        await file.writeAsString('''$common${source}policy:
  minimumSequence: 7
  exclusiveStorage: true
  autoDownload: true
  installOnExit: true
  retries: 0
  parallelism: 6
  cacheBytes: 100
  reserveBytes: 1024
  previewDownload: true
  confirmLargerDownload: true
  reusePreviousInstaller: true
build:
  format: appimage
  sequence: 8
  out: dist
  packaging: {bundle: release, runner: demo, tool: private-tool, icon: icon.png, runtime: runtime}
''');
        final project = await readProject(file);
        expect(project.build['packaging']['runner'], 'demo');
        expect(
          project.build['packaging']['tool'],
          p.join(root.path, 'private-tool'),
        );
        expect(jsonEncode(project.runtime), isNot(contains('private-tool')));
        final config = parse(jsonEncode(project.runtime));
        expect(config.autoDownload, isTrue);
        expect(config.installOnExit, isTrue);
        DesktopFeed bind([bool? override]) => config.desktop(
          directory: root.path,
          prepareToQuit: () async => false,
          quit: () async {},
          exclusiveStorage: override,
        );
        final desktop = bind();
        expect(desktop.exclusiveStorage, isTrue);
        expect(bind(false).exclusiveStorage, isFalse);
        expect(desktop.minimumSequence, 7);
        expect(desktop.retries, 0);
        expect(desktop.parallelism, 6);
        expect(desktop.cacheBytes, 100);
        expect(desktop.reserveBytes, 1024);
        expect(desktop.previewDownload, isTrue);
        expect(desktop.confirmLargerDownload, isTrue);
        expect(desktop.reusePreviousInstaller, isTrue);
      },
    );
  }
  test('rejects incompatible packaging and untrusted policy fields', () async {
    for (final extra in [
      'policy: {exclusiveStorage: yes}',
      'policy: {parallelism: 0}',
      'policy: {retries: 6}',
      'policy: {cacheBytes: -1}',
      'policy: {token: value}',
      'policy: {windowsThumbprint: "${'A' * 40}"}',
      'policy: {minimumSequence: 2}\nbuild: {sequence: 1}',
      'build: {packaging: {runner: demo.exe, bundle: release, tool: iscc.exe}}',
      for (final runner in ['../app', 'demo.exe', 'abc;'])
        'build: {format: appimage, out: dist, packaging: {runner: "$runner", bundle: b, tool: t, icon: i, runtime: r}}',
    ]) {
      await file.writeAsString('$common$feed$extra');
      await expectLater(readProject(file), throwsFormatException);
    }
    final pinned =
        '${common.replaceFirst('linux-x64', 'windows-x64')}${feed}policy: {windowsThumbprint: "${'A' * 40}"}\n';
    await file.writeAsString(pinned);
    final project = await readProject(file);
    expect(project.runtime.windowsThumbprint, 'A' * 40);
    await file.writeAsString('${pinned}build: {format: inno, out: release}');
    await expectLater(readProject(file), throwsFormatException);
  });
  test('unknown, incompatible and secret fields fail without reflecting input', () async {
    const secret = 'private-preview-token';
    for (final body in [
      '${common.replaceFirst("schema: 1", "schema: 2")}$feed',
      '${common.replaceFirst("linux-x64", "android-arm64")}$feed',
      '${common.replaceFirst(key, secret)}$feed',
      '${common}feed: https://user:$secret@example.invalid/update.json',
      '${common}feed: https://example.invalid/update.json?auth=$secret',
      '${common}feed: http://example.invalid/update.json',
      '${common}github: {owner: demo, repository: demo, token: $secret}',
      '$common${feed}github: {owner: demo, repository: demo}',
      '$common${feed}publicKey: $secret',
      '$common${feed}version: 1.0.0',
      '$common${feed}unexpected: $secret',
      '$common${feed}build: {signingKey: $secret}',
      '$common${feed}build: {installer: demo.exe}',
      '$common${feed}build: {mandatory: true, rollout: 45}',
      '$common${feed}build: {baseline: 2.1.0}',
      '$common${feed}build: {installer: demo.rpm, autoMapFrom: old.rpm, fastCdc: true}',
      '$common${feed}build: {installer: demo.rpm, aotBuild: {entry: demo, installed: a, updated: b}}',
      '$common${feed}build: {installer: demo.deb, aotBuild: {seed: $secret}}',
      '$common${feed}invalid: [$secret',
      'a' * 65537,
    ]) {
      await file.writeAsString(body);
      await expectLater(
        readProject(file),
        throwsA(
          isA<FormatException>().having(
            (e) => e.toString(),
            'redacted',
            isNot(contains(secret)),
          ),
        ),
      );
    }
  });
}
