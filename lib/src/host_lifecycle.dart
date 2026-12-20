// Host callbacks are local code. No event from a feed can run commands.
part of 'core.dart';

/// Milestones available to a native application or its external launcher.
enum HostPhase {
  /// The host reported its first healthy launch in this profile.
  firstRun,

  /// Save drafts and stop native work before the installer handoff.
  beforeUpdate,

  /// The running app reported health with a different installed version.
  afterUpdate,

  /// The installer handoff or supervised launch failed.
  failure,

  /// The launcher committed the selection of the previous installation.
  rollback,

  /// The updater is about to request a relaunch from the installer.
  restart,

  /// The host's own removal workflow is about to uninstall this application.
  beforeUninstall,
}

/// The affected release and, for a transition, its predecessor. On rollback
/// `version` identifies the restored version and `previous` the rejected one.
typedef HostEvent = ({HostPhase phase, String version, String? previous});

/// A previous startup callback may have modified data before interruption.
/// Inspect the application transaction before calling [HostLifecycle.resolve].
final class InterruptedHostHook implements Exception {
  /// Version that began the pending callback.
  final String version;

  /// Describes a pending host-side operation.
  const InterruptedHostHook(this.version);

  @override
  String toString() => 'Unresolved host startup hook for $version';
}

/// Optional native hooks. Give each installation and profile its own private
/// [directory], outside the executable tree. Use one owner isolate per process.
/// Call [confirmHealthy] from the running app after checking its real version
/// and restoring the profile. An installer handoff never updates this marker.
final class HostLifecycle {
  /// Private host-owned storage, independent from the launcher's journal.
  final Directory directory;

  /// Return false to veto preparation, restart or host-managed removal.
  /// Startup callbacks must return true to commit the new healthy marker.
  /// Failure and rollback notifications are informational.
  final FutureOr<bool> Function(HostEvent event) onEvent;

  /// Deadline for each asynchronous callback. Timing out cannot interrupt
  /// application code. A late response can never authorize a handoff.
  final Duration timeout;
  bool _busy = false;

  /// Creates local hooks. Calls are serialized by the caller. Overlapping
  /// requests fail closed while a timed-out callback is still running.
  HostLifecycle({
    required this.directory,
    required this.onEvent,
    this.timeout = const Duration(seconds: 15),
  }) {
    if (timeout <= Duration.zero) throw ArgumentError.value(timeout);
  }

  Future<bool> _call(HostPhase phase, String version, [String? previous]) {
    if (_busy) return Future.error(StateError('Host callback still running'));
    _busy = true;
    final event = (phase: phase, version: version, previous: previous);
    final elapsed = Stopwatch()..start();
    return Future<bool>.sync(() => onEvent(event))
        .then((answer) {
          if (elapsed.elapsed >= timeout) {
            throw TimeoutException(
              'Host callback exceeded its deadline',
              timeout,
            );
          }
          return answer;
        })
        .whenComplete(() => _busy = false)
        .timeout(timeout);
  }

  /// Ask before starting an app-owned uninstall. An OS uninstall may run
  /// independently and cannot be intercepted by this API.
  Future<bool> beforeUninstall(String version) =>
      _call(HostPhase.beforeUninstall, version);

  /// Best-effort observation by the launcher. A listener cannot prevent
  /// recovery, change a verification result or override an existing error.
  Future<void> reportFailure(String version, {String? previous}) =>
      _observe(HostPhase.failure, version, previous);

  /// Report a committed rollback. This does not select a slot or mark it healthy.
  Future<void> reportRollback(String restored, {required String rejected}) =>
      _observe(HostPhase.rollback, restored, rejected);

  Future<void> _observe(
    HostPhase phase,
    String version,
    String? previous,
  ) async {
    try {
      await _call(phase, version, previous);
    } on Object {
      // Never make a healthy fallback dependent on a notification.
    }
  }

  /// Commit this version only after its one-time startup callback succeeds.
  /// An error, timeout, false result or interruption leaves a pending marker.
  /// Subsequent attempts throw [InterruptedHostHook] until reconciled.
  Future<void> confirmHealthy(String installed) => _withMarker(installed, (
    healthy,
    pending,
  ) async {
    if (pending != null) throw InterruptedHostHook(pending);
    if (healthy == installed) return;
    await _write(healthy, installed);
    final phase = healthy == null ? HostPhase.firstRun : HostPhase.afterUpdate;
    if (!await _call(phase, installed, healthy)) {
      throw InterruptedHostHook(installed);
    }
    await _write(installed, null);
  });

  /// Reconcile a specific interrupted startup callback after checking the
  /// host's transaction log. Set [completed] to false only after the original
  /// changes have been rolled back and a fresh attempt is known to be safe.
  Future<void> resolve(String version, {required bool completed}) =>
      _withMarker(version, (healthy, pending) async {
        if (pending != version) throw StateError('No matching pending hook');
        await _write(completed ? version : healthy, null);
      });

  File get _file => File(p.join(directory.path, 'host-lifecycle.json'));

  static bool _valid(Object? value) =>
      value is String &&
      value.length <= 128 &&
      Version.parse(value).toString() == value;

  Future<void> _withMarker(
    String version,
    Future<void> Function(String?, String?) body,
  ) async {
    if (!_valid(version)) throw const FormatException('Expected a version');
    if (_busy) throw StateError('Host callback still running');
    final owner = _StorageOwner(directory, 'host.lifecycle');
    try {
      await owner.use(() async {
        await _requireDirectory(directory);
        final marker = _file;
        if (!await _regularOrAbsent(marker)) return body(null, null);
        const invalid = FormatException('Invalid host lifecycle marker');
        if (await marker.length() > 1024) throw invalid;
        final state = jsonDecode(await marker.readAsString());
        if (state is! Map ||
            state.length != 3 ||
            state['schema'] != 1 ||
            !state.containsKey('healthy') ||
            !state.containsKey('pending') ||
            state['healthy'] != null && !_valid(state['healthy']) ||
            state['pending'] != null && !_valid(state['pending'])) {
          throw invalid;
        }
        await body(state['healthy'], state['pending']);
      });
    } finally {
      await owner.close();
    }
  }

  Future<void> _write(String? healthy, String? pending) async {
    await _replaceLocal(
      _file,
      File('${_file.path}.next'),
      utf8.encode(
        jsonEncode({'schema': 1, 'healthy': healthy, 'pending': pending}),
      ),
    );
  }
}
