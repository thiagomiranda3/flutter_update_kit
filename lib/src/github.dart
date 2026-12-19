// Resolve one public GitHub release and pin every request to that tag.
// GitHub metadata never supplies hostnames, commands or keys to the client.
part of '../flutter_update_kit.dart';

class GitHubReleases {
  final String owner, repository, manifest;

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

  ({Uri url, String version})? _select(List<dynamic> entries, String channel) {
    Version? newest;
    String? winner;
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
      }
    }
    if (winner == null) return null;
    return (url: _asset(winner), version: newest.toString());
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
  Future<({Uri url, String? version})?> _locate() async {
    final source = github;
    if (source == null) return (url: feed, version: null);
    final entries =
        jsonDecode(await _readRemote(source._api, 4 * 1024 * 1024)) as List;
    return source._select(entries, channel);
  }
}
