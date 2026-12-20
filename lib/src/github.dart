// Resolve one public or private GitHub release and pin every request to that tag.
// GitHub metadata never supplies hostnames, commands or keys to the client.
part of 'core.dart';

// Primary limits use absolute UTC seconds. Estimate the wait from the
// response date when available, even if the device clock runs fast.
DateTime? _githubRetryAt(
  Map<String, String> headers,
  int status,
  DateTime now,
  DateTime? retry,
) {
  final exhausted = headers['x-ratelimit-remaining']?.trim() == '0';
  if (!exhausted) {
    return retry ??
        (status == 429 ? now.add(const Duration(minutes: 1)) : null);
  }
  final raw = headers['x-ratelimit-reset']?.trim() ?? '';
  if (RegExp(r'^[0-9]{1,16}$').hasMatch(raw)) {
    var reference = now;
    final date = headers['date'];
    if (date != null && date.length <= 64) {
      try {
        reference = HttpDate.parse(date);
      } on Object {
        // Fall back to the local clock.
      }
    }
    final seconds = int.parse(raw) - reference.millisecondsSinceEpoch ~/ 1000;
    if (seconds > 0) {
      final reset = now.add(Duration(seconds: min(seconds, 86400)));
      if (retry == null || reset.isAfter(retry)) return reset;
    }
  }
  return retry ?? now.add(const Duration(minutes: 1));
}

extension _GitHubSource on GitHubReleases {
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
          ? source.api
          : source.api.replace(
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

/// Internal publisher bridge. Reuse the client's bounded discovery, trusted
/// asset locations and credential handling without modifying installation state.
extension GitHubBaseline on UpdateKit {
  /// Open the latest published tag, independently of rollout and install state.
  Future<({Release release, Future<void> Function(File) fetch})?>
  githubBaseline() async {
    final repository = github!;
    final source = await _locate();
    if (source == null) return null;
    final release = await _authenticate(
      await _readRemote(
        source.assets[repository.manifest] ?? source.url,
        _manifestLimit,
      ),
    );
    _require(release.version == source.version, 'GitHub tag mismatch');
    Future<void> fetch(File file) async {
      final installer = release.installer!;
      final url = source.assets.isEmpty
          ? source.url.resolve(installer.name)
          : source.assets[installer.name];
      _require(url != null, 'Missing GitHub installer');
      final sink = await file.open(mode: FileMode.write);
      try {
        await _fetch(url!, installer.size, (bytes) async {
          await sink.writeFrom(bytes);
        });
        await sink.flush();
      } finally {
        await sink.close();
      }
    }

    return (release: release, fetch: fetch);
  }
}
