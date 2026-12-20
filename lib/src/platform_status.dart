// Read-only session telemetry. Only check timestamps are suitable for storage.
import 'platform_contract.dart';

/// Operation currently occupying a platform session.
enum PlatformOperation {
  /// The session can accept a new request.
  idle,

  /// Resolving an offer.
  checking,

  /// Preparing an installer without exiting.
  staging,

  /// Requesting a handoff, possibly including a download.
  applying,

  /// The owner ended the session.
  closed,
}

/// Snapshot for a settings page. A handoff does not prove installation.
final class PlatformStatus {
  /// Installed version supplied by the host, if known.
  final String? currentVersion;

  /// Latest actionable offer. Cleared before a refresh.
  final PlatformOffer? offer;

  /// Exclusive operation, independent of downloads controlled by Play.
  final PlatformOperation operation;

  /// UTC start of the latest actual check.
  final DateTime? lastAttempt;

  /// UTC completion of the last successful check, including a current result.
  final DateTime? lastSuccess;

  /// UTC deadline of the active foreground or headless check timer.
  final DateTime? nextCheck;

  /// Earliest UTC retry indicated by the driver when sampled.
  final DateTime? retryAt;

  /// Last operation failure. May contain private information. Do not log it.
  final Object? error;

  /// Most recent transfer event or initial download snapshot from a check.
  final StoreProgress? progress;

  /// Average response body bytes per second, if measured by the adapter.
  final int? bytesPerSecond;

  /// A verified installer or Play download awaits another approval. Null
  /// means the adapter has no reliable answer, including after a handoff.
  final bool? pendingRestart;

  /// Immutable view of a session at one point in time.
  const PlatformStatus({
    required this.currentVersion,
    required this.offer,
    required this.operation,
    required this.lastAttempt,
    required this.lastSuccess,
    required this.nextCheck,
    required this.retryAt,
    required this.error,
    required this.progress,
    required this.bytesPerSecond,
    required this.pendingRestart,
  });

  /// Last known release label or Play version code available for approval.
  String? get offeredVersion => offer?.version;

  /// Assembled fraction. A zero byte count is meaningful with a known total.
  double? get fraction {
    final sample = progress;
    if (sample == null || sample.total <= 0) return null;
    return (sample.bytes / sample.total).clamp(0.0, 1.0);
  }
}
