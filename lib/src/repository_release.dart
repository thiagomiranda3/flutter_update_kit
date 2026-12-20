// GitLab project releases and Gitea repository releases. Metadata is only
// discovery. The selected tag must agree with the signed manifest.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:pub_semver/pub_semver.dart';

import 'github_releases.dart';
import 'remote_publication.dart' show checkPublicationFeed;
import 'response_body.dart';

/// Asset locations for one non-draft release, pinned to the configured origin.
typedef RepositoryRelease = ({String version, Map<String, Uri> assets});

/// Select the highest eligible SemVer tag from a bounded release list.
/// Private tokens go to the configured release API only, never asset links.
Future<RepositoryRelease?> repositoryRelease(
  http.Client client,
  Uri endpoint,
  Uri feed,
  String channel, {
  required bool gitlab,
  String? token,
}) async {
  checkPublicationFeed(feed);
  final pattern = gitlab
      ? RegExp(r'^/api/v4/projects/[0-9]+/releases$')
      : RegExp(r'^/api/v1/repos/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/releases$');
  if (endpoint.scheme != 'https' ||
      endpoint.host.isEmpty ||
      endpoint.userInfo.isNotEmpty ||
      endpoint.hasQuery ||
      endpoint.hasFragment ||
      !pattern.hasMatch(endpoint.path) ||
      (token != null && !RegExp(r'^[!-~]{1,4096}$').hasMatch(token))) {
    throw const FormatException('Expected an HTTPS releases API endpoint');
  }
  Version? best;
  RepositoryRelease? result;
  for (var page = 1; page <= 10; page++) {
    final uri = endpoint.replace(
      queryParameters: {'page': '$page', gitlab ? 'per_page' : 'limit': '30'},
    );
    final abort = Completer<void>();
    const timeout = Duration(seconds: 15);
    const limit = 4 * 1024 * 1024;
    final timer = Timer(timeout, abort.complete);
    late final List entries;
    try {
      final request =
          http.AbortableRequest('GET', uri, abortTrigger: abort.future)
            ..followRedirects = false
            ..headers['Accept-Encoding'] = 'identity';
      if (token != null) {
        if (gitlab) {
          request.headers['PRIVATE-TOKEN'] = token;
        } else {
          request.headers['Authorization'] = 'token $token';
        }
      }
      final response = await client.send(request).timeout(timeout);
      final actual = switch (response) {
        http.BaseResponseWithUrl(:final url) => url,
        _ => uri,
      };
      if (response.isRedirect ||
          actual != uri ||
          (response.request != null && response.request!.url != uri) ||
          response.statusCode != 200 ||
          response.headers.containsKey('content-range') ||
          (response.headers['content-encoding'] ?? 'identity') != 'identity' ||
          (response.contentLength ?? 0) > limit) {
        discardBody(response);
        throw const FormatException();
      }
      final bytes = <int>[];
      await consumeBody(response.stream, uri, abort, (part) {
        if (bytes.length + part.length > limit) {
          throw const FormatException();
        }
        bytes.addAll(part);
      }, idleTimeout: timeout);
      if ((response.contentLength ?? bytes.length) != bytes.length) {
        throw const FormatException();
      }
      entries = jsonDecode(utf8.decode(bytes)) as List;
      if (entries.length > 30) throw const FormatException();
    } on Object {
      throw const FormatException(
        'Check API access, response limits and rate limits before retrying',
      );
    } finally {
      timer.cancel();
      if (!abort.isCompleted) abort.complete();
    }
    for (final item in entries.whereType<Map>()) {
      if (gitlab
          ? item['upcoming_release'] == true
          : item['draft'] != false ||
                (channel == 'stable' && item['prerelease'] != false)) {
        continue;
      }
      final tag = item['tag_name'];
      if (tag is! String || !releaseFilename.hasMatch(tag)) continue;
      final Version version;
      try {
        version = Version.parse(tag.startsWith('v') ? tag.substring(1) : tag);
      } on FormatException {
        continue;
      }
      if (version.build.isNotEmpty ||
          (channel == 'stable' && version.isPreRelease) ||
          (best != null && version < best)) {
        continue;
      }
      final assets = item['assets'];
      final links = gitlab && assets is Map ? assets['links'] : assets;
      if (links is! List) continue;
      final locations = <String, Uri>{};
      for (final link in links.whereType<Map>()) {
        final name = link['name'];
        final value = gitlab ? link['url'] : link['browser_download_url'];
        if (name is! String ||
            !releaseFilename.hasMatch(name) ||
            value is! String ||
            value.length > 8192) {
          continue;
        }
        final url = Uri.tryParse(value);
        if (url == null ||
            url.scheme != 'https' ||
            url.host.isEmpty ||
            url.origin != feed.origin ||
            url.userInfo.isNotEmpty ||
            url.hasQuery ||
            url.hasFragment ||
            !url.path.endsWith('/$name')) {
          continue;
        }
        if (locations.containsKey(name)) {
          throw const FormatException('Ambiguous release asset');
        }
        locations[name] = url;
      }
      if (!locations.containsKey('update.json')) continue;
      if (version == best) {
        throw const FormatException('Ambiguous repository release version');
      }
      result = (version: version.toString(), assets: locations);
      best = version;
    }
    if (entries.length < 30) break;
  }
  return result;
}
