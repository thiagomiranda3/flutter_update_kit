// Public desktop settings compiled into a trusted application asset.
// Never accept the feed URL or verification key from the update server.
import 'dart:convert';

import 'github_releases.dart';
import 'platform_contract.dart';
import 'release_version.dart';
import 'windows_installer.dart';

/// Public subset of a desktop update_kit.yaml project.
final class DesktopConfig {
  /// Signed application identifier.
  final String app;

  /// Windows or Linux target including architecture.
  final String target;

  /// Installed Flutter version, including build metadata when present.
  final String version;

  /// Selected release channel.
  final String channel;

  /// Base64 Ed25519 verification key.
  final String publicKey;

  /// Public manifest location for a static feed.
  final Uri? feed;

  /// GitHub Releases discovery settings.
  final GitHubReleases? github;

  DesktopConfig._(
    this.app,
    this.target,
    this.version,
    this.channel,
    this.publicKey,
    this.feed,
    this.github,
  );

  /// Parse the bundled JSON emitted by the runtime-config command. Pass
  /// independently known host metadata to fail on a stale or wrong asset.
  factory DesktopConfig.parse(
    String source, {
    required String installedVersion,
    required String app,
    required String target,
  }) {
    try {
      if (source.length <= 8192) {
        final config = decodeDesktopConfig(jsonDecode(source));
        if (config.version == installedVersion &&
            config.app == app &&
            config.target == target) {
          return config;
        }
      }
    } on Object {
      // Malformed JSON and decoder errors can quote the supplied text.
    }
    throw const FormatException(
      'Invalid or stale bundled desktop configuration',
    );
  }

  /// Generate the public JSON fields. Excludes build paths, credentials
  /// and host-owned install approval policy.
  Map<String, Object> toJson() => {
    'schema': 1,
    'app': app,
    'target': target,
    'version': version,
    'channel': channel,
    'publicKey': publicKey,
    if (feed != null) 'feed': feed.toString(),
    if (github case final source?)
      'github': {
        'owner': source.owner,
        'repository': source.repository,
        'manifest': source.manifest,
        'maxPages': source.maxPages,
      },
  };

  /// Bind trusted local storage, temporary credentials and exit handling.
  DesktopFeed desktop({
    required String directory,
    required Future<bool> Function() prepareToQuit,
    required Future<void> Function() quit,
    Future<String> Function()? accessToken,
    bool exclusiveStorage = false,
    WindowsInstaller windowsInstaller = WindowsInstaller.interactive,
  }) {
    if (github case final source?) {
      return GitHubDesktopFeed(
        source: source,
        app: app,
        target: target,
        channel: channel,
        publicKey: publicKey,
        directory: directory,
        prepareToQuit: prepareToQuit,
        quit: quit,
        accessToken: accessToken,
        exclusiveStorage: exclusiveStorage,
        windowsInstaller: windowsInstaller,
      );
    }
    return DesktopFeed(
      url: feed!,
      app: app,
      target: target,
      channel: channel,
      publicKey: publicKey,
      directory: directory,
      prepareToQuit: prepareToQuit,
      quit: quit,
      accessToken: accessToken,
      exclusiveStorage: exclusiveStorage,
      windowsInstaller: windowsInstaller,
    );
  }
}

/// Shared validation for offline project compilation and app startup.
DesktopConfig decodeDesktopConfig(Object? data) {
  Never invalid() =>
      throw const FormatException('Invalid desktop configuration');
  if (data is! Map ||
      data['schema'] is! int ||
      data['schema'] != 1 ||
      data.keys.any(
        (k) => !const {
          'schema',
          'app',
          'target',
          'version',
          'channel',
          'publicKey',
          'feed',
          'github',
        }.contains(k),
      ) ||
      data.containsKey('feed') == data.containsKey('github')) {
    invalid();
  }
  String field(String key) {
    final value = data[key];
    if (value is! String || !releaseFilename.hasMatch(value)) invalid();
    return value;
  }

  final app = field('app');
  final target = field('target');
  if (!RegExp(r'^(windows|linux)-(x64|arm64)$').hasMatch(target)) invalid();
  final version = field('version');
  releaseVersion(version);
  final channel = field('channel');
  final key = data['publicKey'];
  if (key is! String || key.length != 44) invalid();
  final bytes = base64Decode(key);
  if (bytes.length != 32 || base64Encode(bytes) != key) invalid();
  Uri? feed;
  GitHubReleases? github;
  if (data.containsKey('feed')) {
    final raw = data['feed'];
    if (raw is! String || raw.length > 2048 || !raw.startsWith('https://')) {
      invalid();
    }
    feed = Uri.parse(raw);
    if (feed.host.isEmpty ||
        feed.userInfo.isNotEmpty ||
        feed.hasQuery ||
        feed.hasFragment ||
        feed.toString() != raw ||
        feed.pathSegments.isEmpty ||
        feed.pathSegments.last != 'update.json' ||
        feed.pathSegments.any((s) => !releaseFilename.hasMatch(s))) {
      invalid();
    }
  } else {
    final g = data['github'];
    if (g is! Map ||
        g.keys.any(
          (k) => !const {
            'owner',
            'repository',
            'manifest',
            'maxPages',
          }.contains(k),
        ) ||
        g['owner'] is! String ||
        g['repository'] is! String ||
        (g.containsKey('manifest') && g['manifest'] != 'update.json') ||
        (g.containsKey('maxPages') && g['maxPages'] is! int)) {
      invalid();
    }
    github = GitHubReleases(
      owner: g['owner'],
      repository: g['repository'],
      manifest: 'update.json',
      maxPages: g['maxPages'] ?? 1,
    );
  }
  return DesktopConfig._(app, target, version, channel, key, feed, github);
}
