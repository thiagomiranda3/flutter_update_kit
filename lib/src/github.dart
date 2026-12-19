// Resolve one public or private GitHub release and pin every request to that tag.
// GitHub metadata never supplies hostnames, commands or keys to the client.
part of 'core.dart';

/// Release tag source for a public or private GitHub repository.
class GitHubReleases {
  /// Account name, repository name and signed JSON asset basename.
  final String owner, repository, manifest;

  /// Maximum 30-entry pages to scan, from one (the default) to ten.
  final int maxPages;

  /// Validates the repository components and manifest filename.
  GitHubReleases({
    required this.owner,
    required this.repository,
    required this.manifest,
    this.maxPages = 1,
  }) {
    _require(maxPages >= 1 && maxPages <= 10, 'Invalid GitHub page limit');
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
    try {
      return utf8.decode(builder.takeBytes());
    } on FormatException {
      throw const FormatException('Invalid response encoding');
    }
  }

  /// Select across bounded pages without following remote pagination URLs.
  Future<({Uri url, String? version, Map<String, Uri> assets})?>
  _locate() async {
    final source = github;
    if (source == null) {
      return (url: feed, version: null, assets: const <String, Uri>{});
    }
    ({Uri url, String version, Map<String, Uri> assets})? best;
    for (var page = 1; page <= source.maxPages; page++) {
      final address = page == 1
          ? source._api
          : source._api.replace(
              queryParameters: {'page': '$page', 'per_page': '30'},
            );
      final body = await _readRemote(address, 4 * 1024 * 1024);
      final Object? entries;
      try {
        entries = jsonDecode(body);
      } on FormatException {
        // Decoder exceptions carry the source, including private release notes.
        throw const FormatException('Invalid GitHub release page');
      }
      if (entries is! List || entries.length > 30) {
        throw const FormatException('Invalid GitHub release page');
      }
      final candidate = source._select(entries, channel, accessToken != null);
      if (candidate != null &&
          (best == null ||
              _version(candidate.version) > _version(best.version))) {
        best = candidate;
      }
      if (entries.length < 30) break;
    }
    return best;
  }
}

// A temporary CDN URL can authorize a private download. Keep the original
// API location and error category, never the redirect or adapter message.
Never _assetError(Object error, Uri origin) {
  if (error is http.RequestAbortedException) {
    throw http.RequestAbortedException(origin);
  }
  if (error is TimeoutException) {
    throw TimeoutException('GitHub asset timed out', error.duration);
  }
  if (error is http.ClientException || error is SocketException) {
    throw http.ClientException('GitHub asset transfer failed', origin);
  }
  throw HttpException('GitHub asset unavailable', uri: origin);
}
