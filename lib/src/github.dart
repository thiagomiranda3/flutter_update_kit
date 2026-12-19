// Resolve one public or private GitHub release and pin every request to that tag.
// GitHub metadata never supplies hostnames, commands or keys to the client.
part of '../flutter_update_kit.dart';

/// Release tag source for a public or private GitHub repository.
class GitHubReleases {
  /// Account name, repository name and signed JSON asset basename.
  final String owner, repository, manifest;

  /// Validates the repository components and manifest filename.
  GitHubReleases({
    required this.owner,
    required this.repository,
    required this.manifest,
  }) {
    for (final part in [owner, repository, manifest]) {
      _require(_filename.hasMatch(part), 'Invalid GitHub name');
    }
    _require(manifest.endsWith('.json'), 'Expected a JSON manifest asset');
  }

  Uri get _api =>
      Uri.https('api.github.com', '/repos/$owner/$repository/releases');
  Uri _asset(String tag) => Uri.https(
    'github.com',
    '/$owner/$repository/releases/download/$tag/$manifest',
  );

  ({Uri url, String version, Map<String, Uri> assets})? _select(
    List<dynamic> entries,
    String channel,
    bool authenticated,
  ) {
    Version? newest;
    String? winner;
    final locations = <String, Uri>{};
    for (final item in entries.whereType<Map>()) {
      if (item['draft'] != false ||
          (channel == 'stable' && item['prerelease'] != false)) {
        continue;
      }
      final tag = item['tag_name'];
      if (tag is! String || !_filename.hasMatch(tag)) continue;
      final assets = item['assets'];
      if (assets is! List ||
          !assets.whereType<Map>().any(
            (a) => a['name'] == manifest && a['state'] == 'uploaded',
          )) {
        continue;
      }
      Version version;
      try {
        version = _version(tag.startsWith('v') ? tag.substring(1) : tag);
      } on FormatException {
        continue;
      }
      if (channel == 'stable' && version.isPreRelease) continue;
      if (newest == null || newest < version) {
        newest = version;
        winner = tag;
        if (authenticated) {
          locations.clear();
          for (final asset in assets.whereType<Map>()) {
            final id = asset['id'];
            final name = asset['name'];
            if (asset['state'] == 'uploaded' &&
                id is int &&
                id > 0 &&
                name is String &&
                _filename.hasMatch(name)) {
              locations[name] = Uri.https(
                'api.github.com',
                '/repos/$owner/$repository/releases/assets/$id',
              );
            }
          }
          _require(locations.containsKey(manifest), 'Missing asset id');
        }
      }
    }
    if (winner == null) return null;
    return (
      url: _asset(winner),
      version: newest.toString(),
      assets: Map<String, Uri>.unmodifiable(locations),
    );
  }

  bool _owns(Uri directory, String version) =>
      _asset(version).resolve('.') == directory ||
      _asset('v$version').resolve('.') == directory;
}

extension _ReleaseFeed on UpdateKit {
  Future<String> _readRemote(Uri url, int limit) async {
    final builder = BytesBuilder(copy: false);
    await _retry(() async {
      builder.clear();
      await _fetch(url, limit, builder.add);
    }, url);
    return utf8.decode(builder.takeBytes());
  }

  /// The API returns the newest 30 entries. Use distinct manifest names
  /// across channels to avoid mixing stable and beta release trains.
  Future<({Uri url, String? version, Map<String, Uri> assets})?>
  _locate() async {
    final source = github;
    if (source == null) {
      return (url: feed, version: null, assets: const <String, Uri>{});
    }
    final entries =
        jsonDecode(await _readRemote(source._api, 4 * 1024 * 1024)) as List;
    return source._select(entries, channel, accessToken != null);
  }
}
