// Transport-independent update state. Store offers never carry executable URLs.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:pub_semver/pub_semver.dart';

import 'github_releases.dart';
import 'response_body.dart';
import 'retry_after.dart';
import 'windows_installer.dart';

/// A release that the current installation can act on.
class PlatformOffer {
  /// Human-readable release version or Google Play version code.
  final String version;

  /// Native Sparkle build, which may change independently of [version].
  final String? build;

  /// Whether Sparkle marked the update as critical. The host decides if
  /// this should block dismissal via the prompt's require callback.
  final bool critical;

  /// Plain text from the store or verified manifest.
  final String notes;

  /// Whether the host should keep the prompt visible.
  final bool mandatory;

  /// Deadline from a signed desktop feed. Refresh at this instant before
  /// enforcing the updated [mandatory] decision, including after deferral.
  final DateTime? mandatoryAfter;

  /// Android download state or 'ready' for a verified desktop installer.
  /// Defaults to 'idle' before handoff.
  final String phase;

  /// Whether Google Play allows background transfer.
  final bool flexible;

  /// Whether Google Play allows full-screen installation.
  final bool immediate;

  /// An interrupted immediate update that Play asks the host to resume.
  final bool resume;

  /// Play's publisher-defined update priority, zero on other platforms.
  final int priority;

  /// Days since this device learned about the Play update, if known.
  final int? stalenessDays;

  /// Download snapshot at check time. A zero total means unknown.
  final int downloadedBytes, totalBytes;

  /// Expected remaining response body bytes for a desktop installer.
  /// Null when no estimate was requested. A server or cache miss can
  /// still require the complete [totalBytes].
  final int? estimatedDownloadBytes;

  /// A previous attempt could not stay within its smaller estimate. Show
  /// the full installer size and obtain fresh approval before retrying.
  final bool requiresFullDownload;

  /// Initial Play download progress, or null if there is no usable snapshot.
  double? get downloadFraction => phase == 'downloading' && totalBytes > 0
      ? (downloadedBytes / totalBytes).clamp(0.0, 1.0)
      : null;

  /// Describes an available release. A null offer means current.
  const PlatformOffer(
    this.version, {
    this.build,
    this.critical = false,
    this.notes = '',
    this.mandatory = false,
    this.mandatoryAfter,
    this.phase = 'idle',
    this.flexible = false,
    this.immediate = false,
    this.resume = false,
    this.priority = 0,
    this.stalenessDays,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.estimatedDownloadBytes,
    this.requiresFullDownload = false,
  });
}

/// Internal signal to invalidate an offer when its estimated size changes.
class RecheckDownload implements Exception {
  /// Ask the platform session to return false and clear its current offer.
  const RecheckDownload();
}

/// Progress from Play or a signed desktop installer download.
typedef StoreProgress = ({String phase, int bytes, int total, int error});

/// Internal capability for drivers with asynchronous resource cleanup.
abstract interface class DriverShutdown {
  /// Wait for all owned storage to become available again after dispose.
  Future<void> drain();
}

/// Optional scheduling hint for drivers that track server retry deadlines.
abstract interface class CheckCooldown {
  /// Remaining delay before at least one feed origin can be queried.
  Duration get checkCooldown;
}

/// Optional speed measurement for the most recently delivered progress event.
abstract interface class TransferMetrics {
  /// Response body rate, distinct from locally reused bytes.
  int? get bytesPerSecond;
}

/// Optional desktop capability for staging an installer without exiting.
abstract interface class InstallerStaging {
  /// Download and verify this offer. Never prepare to quit or launch it.
  Future<bool> stage(PlatformOffer offer);
}

/// Optional capability for stopping an application-owned transfer.
abstract interface class DownloadControl {
  /// True only while the adapter can prevent installer handoff.
  bool get canCancelDownload;

  /// Requests cancellation and returns false if handoff has already begun.
  bool cancelDownload();
}

/// Optional desktop capability for retaining a resumable partial download.
abstract interface class PausableDownload implements DownloadControl {
  /// Whether a valid partial download can be retained at this point.
  bool get canPauseDownload;

  /// Whether the current offer is paused and can be requested again.
  bool get canResumeDownload;

  /// Requests a pause and returns false if no resumable transfer is active.
  bool pauseDownload();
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
  /// HTTPS URL of the signed manifest or release discovery endpoint.
  final Uri url;

  /// Base64 public Ed25519 verification key.
  final String publicKey;

  /// Lowest signed release sequence the trusted host permits on first use
  /// and during installer activation. Zero preserves legacy feeds.
  final int minimumSequence;

  /// Additional host-pinned verification keys during a signer transition.
  /// Accepts up to four base64 Ed25519 public keys.
  final List<String> additionalPublicKeys;

  /// Public keys retired by this host, including a retired primary key.
  final Set<String> revokedPublicKeys;

  /// App identifier expected in the signed manifest.
  final String app;

  /// Manifest platform and architecture, for example windows-x64.
  final String target;

  /// Local app-private data directory.
  final String directory;

  /// Hold an OS lock for this application's storage until the session closes.
  /// Enable in all cooperating updater processes. Use one updater isolate.
  final bool exclusiveStorage;

  /// Existing private local root for FastCDC reuse by several installations.
  /// Requires [exclusiveStorage] and an absolute path. Only chunks are shared.
  final String? sharedChunkStorage;

  /// Release channel expected in the signed manifest.
  final String channel;

  /// Flushes data and optionally vetoes shutdown.
  final Future<bool> Function() prepareToQuit;

  /// Called after a successful handoff.
  final Future<void> Function() quit;

  /// Absolute path to a previous installer or AppImage used for local reuse.
  /// Only matching blocks contribute to a signed transfer.
  final String? previousInstaller;

  /// Locate a setup file staged for the running version by an earlier host
  /// with this option enabled. [previousInstaller] takes precedence.
  final bool reusePreviousInstaller;

  /// Estimate remaining download bytes during a check. This may scan a
  /// previous installer on a worker isolate before showing the offer.
  final bool previewDownload;

  /// Include a preview and stop if an attempt needs more payload bytes
  /// than shown. Recheck for a new offer before requesting more bytes.
  /// This excludes headers, metadata and unsolicited server traffic.
  final bool confirmLargerDownload;

  /// Optional trusted, absolute local Zstandard executable for signed frames.
  final String? zstdPath;

  /// Additional attempts after a transient failure, from zero to five.
  final int retries;

  /// Maximum concurrent chunk requests, from one to eight.
  final int parallelism;

  /// Deadline for response headers, idle reads and credential callbacks.
  final Duration timeout;

  /// Disk budget for verified FastCDC chunks across upgrades. Zero disables it.
  final int cacheBytes;

  /// Additional free space in bytes to preserve during download and handoff.
  final int reserveBytes;

  /// Supplies a fresh, short-lived bearer credential per request. Restricted
  /// to the configured origin and incompatible with mirrors and presigning.
  final Future<String> Function()? accessToken;

  /// Optional private object gateway. Supply a temporary GET URL with
  /// only a query added, preserving origin and path. Incompatible with mirrors.
  final Future<Uri> Function(Uri object, Map<String, String> headers)? presign;

  /// Public HTTPS fallback directories. The signed feed remains authoritative.
  final List<Uri> mirrors;

  /// Check the signed feed before transfer and again at installer handoff.
  /// Set to false to permit installation using the last verified local policy.
  final bool recheckInstallers;

  /// Host-selected EXE profile. Leave interactive unless the user approved
  /// unattended installation and the package supports the chosen switches.
  /// MSIX handoff always uses the system installer.
  final WindowsInstaller windowsInstaller;

  /// Pinned Authenticode certificate thumbprint for Windows installers.
  /// When provided, the native verifier must also accept the signature.
  final String? windowsThumbprint;

  /// Optional additional local trust policy. Receives the absolute path
  /// of the staged installer. This runs before a final integrity check.
  final Future<bool> Function(String path)? verifyInstaller;

  /// Optional package policy comparing local metadata with the signed
  /// version. Receives the absolute path after [verifyInstaller] succeeds.
  final Future<bool> Function(String path, String version)? verifyPackage;

  /// Pins the desktop feed and lifecycle callbacks.
  const DesktopFeed({
    required this.url,
    required this.publicKey,
    this.minimumSequence = 0,
    this.additionalPublicKeys = const [],
    this.revokedPublicKeys = const {},
    required this.app,
    required this.target,
    required this.directory,
    required this.prepareToQuit,
    required this.quit,
    this.channel = 'stable',
    this.exclusiveStorage = false,
    this.sharedChunkStorage,
    this.previousInstaller,
    this.reusePreviousInstaller = false,
    this.previewDownload = false,
    this.confirmLargerDownload = false,
    this.zstdPath,
    this.retries = 2,
    this.parallelism = 3,
    this.timeout = const Duration(seconds: 30),
    this.cacheBytes = 0,
    this.reserveBytes = 0,
    this.mirrors = const [],
    this.presign,
    this.accessToken,
    this.windowsInstaller = WindowsInstaller.interactive,
    this.windowsThumbprint,
    this.recheckInstallers = true,
    this.verifyInstaller,
    this.verifyPackage,
  });
}

/// Signed desktop installer feed resolved through GitHub Releases.
/// Public repositories need no credential. Private repositories use
/// [accessToken] on GitHub API requests and omit it from CDN requests.
class GitHubDesktopFeed extends DesktopFeed {
  /// Selects the repository, signed manifest filename and pagination limit.
  final GitHubReleases source;

  /// Pins the release source and the same trust and exit policy as [DesktopFeed].
  GitHubDesktopFeed({
    required this.source,
    required super.publicKey,
    super.minimumSequence,
    super.additionalPublicKeys,
    super.revokedPublicKeys,
    required super.app,
    required super.target,
    required super.directory,
    required super.prepareToQuit,
    required super.quit,
    super.channel,
    super.exclusiveStorage,
    super.sharedChunkStorage,
    super.accessToken,
    super.previousInstaller,
    super.reusePreviousInstaller,
    super.previewDownload,
    super.confirmLargerDownload,
    super.zstdPath,
    super.retries,
    super.parallelism,
    super.timeout,
    super.cacheBytes,
    super.reserveBytes,
    super.windowsInstaller,
    super.windowsThumbprint,
    super.recheckInstallers,
    super.verifyInstaller,
    super.verifyPackage,
  }) : super(url: source.api);
}

/// Normalizes App Store versions that omit patch or minor components.
Version marketingVersion(String input) {
  if (input.length > 64 || !RegExp(r'^\d+(\.\d+){0,2}$').hasMatch(input)) {
    throw const FormatException('Expected one to three numeric version parts');
  }
  final parts = input
      .split('.')
      .map(
        (part) =>
            int.tryParse(part) ??
            (throw const FormatException('Invalid version component')),
      )
      .toList();
  return Version(
    parts.first,
    parts.length > 1 ? parts[1] : 0,
    parts.length > 2 ? parts[2] : 0,
  );
}

/// A single bounded metadata lookup owned by a store or browser session.
class MetadataReader {
  final http.Client _client;

  /// Maximum wait for the entire response.
  final Duration timeout;
  Completer<void>? _pending;
  bool _closed = false;
  DateTime? _retryAt;
  String? _limitedOrigin;

  /// Remaining wait for the session's last rate-limited origin.
  Duration get checkCooldown {
    final wait = _retryAt?.difference(DateTime.now());
    return wait != null && wait > Duration.zero ? wait : Duration.zero;
  }

  /// Borrows the adapter's client. The deadline covers headers and body.
  MetadataReader(this._client, {this.timeout = const Duration(seconds: 15)});

  /// Read JSON without redirects or late completion after disposal.
  Future<Map<String, dynamic>> read(Uri url) async {
    if (_closed || _pending != null) {
      throw StateError('Metadata reader closed or busy');
    }
    if (_limitedOrigin == url.origin && checkCooldown > Duration.zero) {
      throw http.ClientException(
        'Update metadata temporarily unavailable',
        url,
      );
    }
    final abort = _pending = Completer<void>();
    final request = http.AbortableRequest(
      'GET',
      url,
      abortTrigger: abort.future,
    )..followRedirects = false;
    try {
      return await Future.any<Map<String, dynamic>>([
        _fetch(request, abort),
        abort.future.then((_) => throw http.RequestAbortedException(url)),
      ]).timeout(timeout);
    } finally {
      _pending = null;
      if (!abort.isCompleted) abort.complete();
    }
  }

  Future<Map<String, dynamic>> _fetch(
    http.AbortableRequest request,
    Completer<void> abort,
  ) async {
    final response = await _client.send(request);
    if (!abort.isCompleted &&
        (response.statusCode == 429 || response.statusCode == 503)) {
      final headers = {
        for (final e in response.headers.entries) e.key.toLowerCase(): e.value,
      };
      final now = DateTime.now().toUtc();
      final deadline = retryDeadline(headers, now);
      if (deadline != null && deadline.isAfter(now)) {
        _limitedOrigin = request.url.origin;
        _retryAt = deadline;
      }
    }
    const limit = 1024 * 1024;
    if (abort.isCompleted ||
        response.statusCode != 200 ||
        (response.contentLength ?? 0) > limit) {
      discardBody(response);
      throw http.ClientException(
        'Invalid update response (${response.statusCode})',
        request.url,
      );
    }
    final bytes = BytesBuilder(copy: false);
    await consumeBody(response.stream, request.url, abort, (chunk) {
      if (bytes.length + chunk.length > limit) {
        throw const FormatException('Update metadata too large');
      }
      bytes.add(chunk);
    });
    final Object? data;
    try {
      data = jsonDecode(utf8.decode(bytes.takeBytes()));
    } on FormatException {
      // A decoder exception can contain a snippet of the remote response.
      throw const FormatException('Malformed update metadata');
    }
    if (data is! Map<String, dynamic>) {
      throw const FormatException('Expected update metadata object');
    }
    return data;
  }

  /// Abort one lookup without closing the reader or the borrowed client.
  void cancelPending() {
    final pending = _pending;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  /// Stops in-flight work, leaving borrowed clients open.
  void dispose() {
    _closed = true;
    cancelPending();
  }
}
