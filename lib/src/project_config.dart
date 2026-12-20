// Offline project settings for the publisher. Excluded from runtime exports.
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';

import 'desktop_config.dart';
import 'github_releases.dart';
import 'release_version.dart';
import 'windows_packaging.dart';

/// One checked runtime asset and the publisher inputs for the same release.
typedef UpdateProject = ({DesktopConfig runtime, Map<String, dynamic> build});

/// Read a versioned project beside its pubspec. Diagnostics never interpolate
/// arbitrary configuration, YAML parser excerpts or credential strings.
Future<UpdateProject> readProject(File file) => _readProject(file, null);

/// Create a new static project after verifying the pubspec, platform and
/// public settings. No private key file is created, opened or replaced.
Future<void> initProject(
  Directory directory,
  String app,
  String target,
  String url,
  String publicKey,
) async {
  final file = File(p.join(directory.path, 'update_kit.yaml'));
  if (await FileSystemEntity.type(file.path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw const FormatException(
      'update_kit.yaml already exists. Existing settings preserved.',
    );
  }
  if (target == 'auto') {
    target = switch (Abi.current()) {
      Abi.windowsX64 => 'windows-x64',
      Abi.windowsArm64 => 'windows-arm64',
      Abi.linuxX64 => 'linux-x64',
      Abi.linuxArm64 => 'linux-arm64',
      _ => throw const FormatException(
        'Choose a Windows or Linux target explicitly for cross-platform setup',
      ),
    };
  }
  if (!const {
        'windows-x64',
        'linux-x64',
        'linux-arm64',
        'windows-arm64',
      }.contains(target) ||
      !await Directory(p.join(directory.path, target.split('-').first))
          .exists()) {
    throw const FormatException(
      'Choose a Windows or Linux target enabled in this Flutter project',
    );
  }
  final fields = <String, Object>{
    'schema': 1,
    'app': app,
    'target': target,
    'publicKey': publicKey,
    'feed': url,
  };
  final data = fields.entries
      .map((e) => '${e.key}: ${jsonEncode(e.value)}')
      .join('\n');
  await _readProject(file, fields);

  await file.create(exclusive: true);
  await file.writeAsString('$data\n', flush: true);
}

Future<Map> _yamlInput(File source) async {
  final raw = await source
      .openRead(0, 65537)
      .fold<List<int>>([], (a, b) => a..addAll(b));
  if (raw.length > 65536) throw const FormatException();
  final data = loadYaml(utf8.decode(raw));
  if (data is! Map) throw const FormatException();
  return data;
}

Future<UpdateProject> _readProject(File file, Map? initial) async {
  final directory = file.absolute.parent.path;
  late final Map settings;
  late final String installed;
  try {
    settings = initial ?? await _yamlInput(file);
    final spec = await _yamlInput(File(p.join(directory, 'pubspec.yaml')));
    installed = spec['version'] as String;
    releaseVersion(installed);
  } on Object {
    throw const FormatException(
      'Expected valid project YAML and a sibling pubspec.yaml with version',
    );
  }
  if (settings.containsKey('version') && settings['version'] != installed) {
    throw const FormatException('Project version differs from pubspec.yaml');
  }
  late final DesktopConfig runtime;
  try {
    final public = {...settings};
    public.remove('build');
    public['version'] = installed;
    public.putIfAbsent('channel', () => 'stable');
    runtime = decodeDesktopConfig(public);
  } on Object {
    throw const FormatException(
      'Check schema, app, target, channel, policy, publicKey and exactly one feed or github source',
    );
  }
  final version = releaseVersion(installed);
  if (runtime.channel == 'stable' && Version.parse(version).isPreRelease) {
    throw const FormatException('Choose a separate channel for prereleases');
  }
  final build = <String, dynamic>{
    'app': runtime.app,
    'target': runtime.target,
    'channel': runtime.channel,
    'version': version,
  };
  if (settings.containsKey('build')) {
    try {
      _build(settings['build'] as Map, directory, build);
      if ((build['sequence'] ?? 0) < runtime.minimumSequence &&
          (build.containsKey('sequence') || build.containsKey('out'))) {
        throw const FormatException();
      }
      // These generators cannot sign the finished EXE yet.
      if (runtime.windowsThumbprint != null &&
          const {'inno', 'nsis'}.contains(build['format'])) {
        throw const FormatException();
      }
    } on Object {
      throw const FormatException(
        'Invalid build fields, input paths or release policy',
      );
    }
  }
  return (runtime: runtime, build: build);
}

void _build(Map fields, String directory, Map<String, dynamic> out) {
  Never invalid() => throw const FormatException();
  String path(Object? v) {
    if (v is! String || v.trim().isEmpty || v.contains('\x00')) invalid();
    return p.normalize(p.join(directory, v));
  }

  for (final key in fields.keys) {
    final value = fields[key];
    switch (key) {
      case 'mapRequestCostBytes' || 'disableInstallerMap':
        out[key] = value;
      case 'windows':
        out[key] = WindowsPackaging.parse(value, fields['format'], directory);
      case 'packaging':
        final linux = fields['format'] == 'appimage';
        final required = {
          'bundle',
          'runner',
          'tool',
          if (linux) ...['icon', 'runtime'],
        };
        if (fields['format'] == null ||
            value is! Map ||
            value.length != required.length ||
            !required.every(value.containsKey)) {
          invalid();
        }
        final runner = value['runner'];
        if (runner is! String ||
            !releaseFilename.hasMatch(runner) ||
            linux == runner.toLowerCase().endsWith('.exe')) {
          invalid();
        }
        out[key] = <String, String>{
          for (final name in required)
            name: name == 'runner' ? runner : path(value[name]),
        };
      case 'format':
        if (!const {'appimage', 'inno', 'nsis'}.contains(value)) invalid();
        out[key] = value;
      case 'base' ||
          'next' ||
          'out' ||
          'installer' ||
          'autoMapFrom' ||
          'zstdPath':
        out[key] = path(value);
      case 'entry' || 'abi' || 'notes' || 'baseline' || 'mandatoryAfter':
        if (value is! String || value.isEmpty) invalid();
        out[key] = value;
      case 'sequence' || 'rollout':
        if (value is! int || value < 0 || (key == 'rollout' && value > 100)) {
          invalid();
        }
        out[key] = value;
      case 'fastCdc' || 'mandatory' || 'restoreAssets' || 'versionedAssets':
        if (value is! bool) invalid();
        out[key] = value;
      case 'assets' || 'serviceFunctions' || 'revoked':
        if (value is! List ||
            value.length > 1024 ||
            value.any((s) => s is! String || s.isEmpty)) {
          invalid();
        }
        out[key] = value.cast<String>().toList();
      case 'aotBuild':
        if (value is! Map ||
            value.keys.any(
              (k) => !const {
                'entry',
                'installed',
                'updated',
                'adaptive',
                'previousInstaller',
                'nativeBytes',
              }.contains(k),
            )) {
          invalid();
        }
        if (value['entry'] is! String ||
            (value['entry'] as String).isEmpty ||
            (value.containsKey('adaptive') && value['adaptive'] is! bool) ||
            (value.containsKey('nativeBytes') &&
                (value['nativeBytes'] is! int || value['nativeBytes'] <= 0))) {
          invalid();
        }
        out[key] = <String, dynamic>{
          'installed': path(value['installed']),
          'updated': path(value['updated']),
          'entry': value['entry'],
          'adaptive': value['adaptive'] ?? false,
          if (value.containsKey('previousInstaller'))
            'previousInstaller': path(value['previousInstaller']),
          if (value.containsKey('nativeBytes'))
            'nativeBytes': value['nativeBytes'],
        };
      default:
        invalid();
    }
  }
  if (out['baseline'] case final String base) {
    if (releaseVersion(base) != base ||
        Version.parse(base) >= Version.parse(out['version'])) {
      invalid();
    }
  }
  if (out['mandatoryAfter'] case final String deadline) {
    if (!DateTime.parse(deadline).isUtc) invalid();
  }
  if ((out['mandatory'] == true || out['mandatoryAfter'] != null) &&
      (out['rollout'] ?? 100) != 100) {
    invalid();
  }
  if (out['format'] != null) {
    final targetMatches = out['format'] != 'appimage'
        ? out['target'] == 'windows-x64'
        : (out['target'] as String).startsWith('linux-');
    if (!targetMatches ||
        out['out'] == null ||
        const {
          'installer',
          'aotBuild',
          'base',
          'next',
          'assets',
          'entry',
          'serviceFunctions',
          'restoreAssets',
        }.any(out.containsKey)) {
      invalid();
    }
  } else if (out['installer'] case final String file) {
    final exts = (out['target'] as String).startsWith('windows-')
        ? const ['.exe', '.msix']
        : const ['.AppImage', '.deb', '.rpm'];
    if (!exts.contains(p.extension(file))) invalid();
  } else if (out['aotBuild'] != null ||
      out['autoMapFrom'] != null ||
      out['fastCdc'] == true ||
      out['zstdPath'] != null) {
    invalid();
  }
  validateMapSettings(out);
  if (out['autoMapFrom'] != null &&
      (out['autoMapFrom'] == out['installer'] ||
          out['fastCdc'] == true ||
          out['aotBuild']?['previousInstaller'] != null)) {
    invalid();
  }
  if (out['zstdPath'] != null &&
      out['autoMapFrom'] == null &&
      out['fastCdc'] != true) {
    invalid();
  }
  if (out['aotBuild'] != null &&
      (out['baseline'] == null ||
          out['abi'] == null ||
          (out['sequence'] ?? 0) < 1)) {
    invalid();
  }
}

/// Validate the publisher's optional cost model for YAML and legacy JSON.
void validateMapSettings(Map<String, dynamic> build) {
  final cost = build['mapRequestCostBytes'];
  if (build.containsKey('mapRequestCostBytes') &&
      (cost is! int ||
          cost < 0 ||
          cost > 1024 * 1024 * 1024 ||
          build['autoMapFrom'] == null)) {
    throw const FormatException(
      'Set a request cost between zero and 1 GiB with autoMapFrom',
    );
  }
  if (build.containsKey('disableInstallerMap') &&
      build['disableInstallerMap'] is! bool) {
    throw const FormatException('Expected a boolean disableInstallerMap');
  }
  if (build['disableInstallerMap'] == true &&
      (build['autoMapFrom'] != null ||
          build['fastCdc'] == true ||
          build['zstdPath'] != null ||
          build['differential'] == true ||
          (build['installer'] == null && build['format'] == null))) {
    throw const FormatException(
      'Disabling installer maps requires an installer without map options',
    );
  }
}

/// Publisher-only Sparkle settings. The signed Info.plist is the runtime
/// source of truth for macOS. No private material belongs in this file.
typedef SparkleProject = ({
  String app,
  String target,
  String publicKey,
  Uri feed,
  String version,
  String sdk,
  String before,
  String after,
  String out,
  bool requireStaple,
});

/// Recognize the macOS schema without changing legacy desktop projects.
Future<SparkleProject?> readSparkleProject(File file) async {
  late final Map yaml;
  try {
    yaml = await _yamlInput(file);
  } on Object {
    throw const FormatException(
      'Expected a readable project YAML file up to 64 KiB',
    );
  }
  final target = yaml['target'];
  if (target is! String || !target.startsWith('macos-')) return null;
  try {
    final build = yaml['build'] as Map;
    const fields = {'schema', 'app', 'target', 'publicKey', 'feed', 'build'};
    const settings = {
      'format',
      'sdk',
      'before',
      'after',
      'out',
      'requireStaple',
    };
    final feed = Uri.parse(yaml['feed'] as String);
    final key = yaml['publicKey'] as String;
    final app = yaml['app'] as String;
    final version =
        (await _yamlInput(
              File(p.join(file.absolute.parent.path, 'pubspec.yaml')),
            ))['version']
            as String;
    if (yaml.length != fields.length ||
        !fields.every(yaml.containsKey) ||
        build.length != settings.length ||
        !settings.every(build.containsKey) ||
        yaml['schema'] is! int ||
        yaml['schema'] != 1 ||
        build['format'] != 'sparkle' ||
        !const {
          'macos-universal',
          'macos-arm64',
          'macos-x64',
        }.contains(yaml['target']) ||
        !RegExp(r'^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$').hasMatch(app) ||
        base64Decode(key).length != 32 ||
        base64Encode(base64Decode(key)) != key ||
        !RegExp(r'^[0-9]+\.[0-9]+\.[0-9]+\+[1-9][0-9]*$').hasMatch(version) ||
        feed.scheme != 'https' ||
        feed.host.isEmpty ||
        feed.hasQuery ||
        feed.userInfo.isNotEmpty ||
        feed.hasFragment ||
        feed.toString() != yaml['feed'] ||
        feed.pathSegments.last != 'appcast.xml' ||
        !feed.pathSegments.every(releaseFilename.hasMatch)) {
      throw const FormatException();
    }
    releaseVersion(version);
    String path(String name) {
      final raw = build[name] as String;
      if (raw.trim().isEmpty || raw.contains('\x00')) {
        throw const FormatException();
      }
      return p.normalize(p.join(file.absolute.parent.path, raw));
    }

    final before = path('before'), after = path('after'), out = path('out');
    if (before == after ||
        !before.endsWith('.app') ||
        !after.endsWith('.app') ||
        [before, after].any((root) => p.isWithin(root, out) || root == out)) {
      throw const FormatException();
    }
    return (
      app: app,
      target: yaml['target'] as String,
      publicKey: key,
      feed: feed,
      version: version,
      sdk: path('sdk'),
      before: before,
      after: after,
      out: out,
      requireStaple: build['requireStaple'] as bool,
    );
  } on Object {
    throw const FormatException(
      'Check the Sparkle schema, app identity, numeric build version and HTTPS appcast',
    );
  }
}
