// Transport-independent update state. Store offers never carry executable URLs.
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:pub_semver/pub_semver.dart';

/// A release that the current installation can act on.
class PlatformOffer {
  /// Human-readable release version or Google Play version code.
  final String version;

  /// Plain text from the store or verified manifest.
  final String notes;

  /// Whether the host should keep the prompt visible.
  final bool mandatory;

  /// Android download state, or idle before handoff.
  final String phase;

  /// Whether Google Play allows background transfer.
  final bool flexible;

  /// Whether Google Play allows full-screen installation.
  final bool immediate;

  /// An interrupted immediate update that Play asks the host to resume.
  final bool resume;

  /// Play's publisher-defined update priority, zero on other platforms.
  final int priority;

  /// Describes an available release. A null offer means current.
  const PlatformOffer(
    this.version, {
    this.notes = '',
    this.mandatory = false,
    this.phase = 'idle',
    this.flexible = false,
    this.immediate = false,
    this.resume = false,
    this.priority = 0,
  });
}

/// Progress from Play or a signed desktop installer download.
typedef StoreProgress = ({String phase, int bytes, int total, int error});

/// Optional capability for stopping an application-owned transfer.
abstract interface class DownloadControl {
  /// True only while the adapter can prevent installer handoff.
  bool get canCancelDownload;

  /// Requests cancellation and returns false if handoff has already begun.
  bool cancelDownload();
}

/// Host implementations must revalidate offers before crossing an install boundary.
abstract class PlatformDriver {
  /// Initializes an adapter owned by one update session.
  PlatformDriver();

  /// Fetches the current eligible release without presenting UI.
  Future<PlatformOffer?> check();

  /// Performs a user-approved handoff. False means cancelled or vetoed.
  Future<bool> apply(PlatformOffer offer, {required bool immediate});

  /// Events for platforms that expose a native download listener.
  Stream<StoreProgress> get progress => const Stream.empty();

  /// Releases owned clients and timers.
  void dispose() {}
}

/// Configuration for signed Windows or Linux installer feeds.
class DesktopFeed {
  /// HTTPS URL of the signed manifest.
  final Uri url;

  /// Base64 public Ed25519 verification key.
  final String publicKey;

  /// App identifier expected in the signed manifest.
  final String app;

  /// Manifest platform and architecture, for example windows-x64.
  final String target;

  /// Local app-private data directory.
  final String directory;

  /// Release channel expected in the signed manifest.
  final String channel;

  /// Flushes data and optionally vetoes shutdown.
  final Future<bool> Function() prepareToQuit;

  /// Called after a successful handoff.
  final Future<void> Function() quit;

  /// Pinned Authenticode certificate thumbprint for Windows installers.
  /// When provided, the native verifier must also accept the signature.
  final String? windowsThumbprint;

  /// Optional additional local trust policy. Receives the absolute path
  /// of the staged installer. This runs before a final integrity check.
  final Future<bool> Function(String path)? verifyInstaller;

  /// Pins the desktop feed and lifecycle callbacks.
  const DesktopFeed({
    required this.url,
    required this.publicKey,
    required this.app,
    required this.target,
    required this.directory,
    required this.prepareToQuit,
    required this.quit,
    this.channel = 'stable',
    this.windowsThumbprint,
    this.verifyInstaller,
  });
}

/// Normalizes App Store versions that omit patch or minor components.
Version marketingVersion(String input) {
  if (!RegExp(r'^\d+(\.\d+){0,2}$').hasMatch(input)) {
    throw const FormatException('Expected one to three numeric version parts');
  }
  final parts = input.split('.').map(int.parse).toList();
  return Version(
    parts.first,
    parts.length > 1 ? parts[1] : 0,
    parts.length > 2 ? parts[2] : 0,
  );
}

/// Reads bounded JSON metadata without following redirects.
Future<Map<String, dynamic>> metadata(http.Client client, Uri url) async {
  final request = http.Request('GET', url)..followRedirects = false;
  const timeout = Duration(seconds: 15);
  final response = await client.send(request).timeout(timeout);
  const limit = 1024 * 1024;
  if (response.statusCode != 200 || (response.contentLength ?? 0) > limit) {
    await response.stream.listen(null).cancel();
    throw http.ClientException(
      'Invalid update response (${response.statusCode})',
      url,
    );
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in response.stream.timeout(timeout)) {
    if (bytes.length + chunk.length > limit) {
      throw const FormatException('Update metadata too large');
    }
    bytes.add(chunk);
  }
  return jsonDecode(utf8.decode(bytes.takeBytes())) as Map<String, dynamic>;
}
