// Shared source configuration. No network calls or platform dependencies.
/// Basename format shared by the signed feed and GitHub asset selector.
final releaseFilename = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]{0,179}$');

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
    if (maxPages < 1 || maxPages > 10) {
      throw const FormatException('Invalid GitHub page limit');
    }
    for (final part in [owner, repository, manifest]) {
      if (!releaseFilename.hasMatch(part)) {
        throw const FormatException('Invalid GitHub name');
      }
    }
    if (!manifest.endsWith('.json')) {
      throw const FormatException('Expected a JSON manifest asset');
    }
  }

  /// Initial GitHub API endpoint for release discovery.
  Uri get api =>
      Uri.https('api.github.com', '/repos/$owner/$repository/releases');
}
