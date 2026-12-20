// One instance per app process. A private, per-contract directory holds
// immutable signed content and a small atomically replaced activation journal.
part of 'core.dart';

/// Current lifecycle step reported in the event stream.
enum Phase {
  /// Resolving the release source.
  checking,

  /// No eligible release found.
  current,

  /// An offer is ready for review.
  available,

  /// Transferring verified content.
  downloading,

  /// Repeating a transient request.
  retrying,

  /// A payload is staged.
  ready,

  /// A module awaits confirmation.
  trial,

  /// A module has been confirmed.
  active,

  /// Restoring the last healthy module.
  rollback,

  /// Handing off to the platform installer.
  installing,

  /// The host cancelled the transfer.
  cancelled,

  /// An operation ended with an error.
  failed,
}

/// A user-requested pause with a resumable prefix on disk. Check the feed
/// again before resuming after a restart. [UpdateKit.download] revalidates
/// the response and restarts at zero if the server cannot resume safely.
class DownloadPaused extends http.RequestAbortedException {
  /// The approved offer whose transfer was paused.
  final Update update;

  /// Logical size of the incomplete file.
  final int received;

  /// Response body bytes consumed during this attempt and its average rate.
  final int transferred, bytesPerSecond;

  DownloadPaused._(
    this.update,
    this.received,
    this.transferred,
    this.bytesPerSecond,
  ) : super();
}

/// Progress sample with assembled and transferred bytes tracked separately.
/// For downloads and ready events, received is the logical file position.
/// Transferred counts accepted response body bytes, including discarded
/// attempts. It can exceed total after a retry or be zero for local reuse.
typedef UpdateEvent = ({
  Phase phase,
  String? version,
  int received,
  int total,
  int transferred,
  int bytesPerSecond,
  Object? error,
  Update? update,
});

/// Validated module value, version and whether it needs health confirmation.
typedef LoadedModule<T> = ({T value, String version, bool trial});

/// One update contract. Keep a single writer for each storage namespace.
class UpdateKit {
  /// Expected application, channel, platform target, installed version and module ABI.
  final String app, channel, target, current, abi;

  /// Manifest URL, GitHub Releases API endpoint or a reserved offline URI.
  /// The offline adapter reads local files only.
  final Uri feed;

  /// Trusted public fallback directories for artifact requests.
  final List<Uri> mirrors;

  /// Optional source for locating signed release assets by tag.
  final GitHubReleases? github;

  /// Optional read-only directory containing update.json and its signed
  /// files. Keep this separate from private storage. No network fallback.
  final Directory? offlineDirectory;
  final Directory _root;

  /// Acquire a nonblocking process lock before the first storage operation.
  /// Use one updater isolate per process, opt in all competing sessions and
  /// await [close] before transferring ownership. The scope is the app ID
  /// and storage directory across targets, versions, ABIs and channels.
  final bool exclusiveStorage;
  late final _owner = exclusiveStorage
      ? _StorageOwner(_root.parent, app)
      : null;

  /// Optional, existing app-private root for sharing verified FastCDC
  /// chunks across installations. Use an absolute local path and enable
  /// [exclusiveStorage] in every installation. Staging, policy, rollout
  /// assignment and resume files remain in each installation's storage.
  /// An estimate, download or explicit shared cleanup can throw
  /// [UpdateStorageBusy] while another installation uses this app/target.
  final Directory? sharedChunkStorage;
  final SimplePublicKey _key;
  final List<SimplePublicKey> _additional;
  final Set<String> _revokedKeys;

  /// Smallest signed sequence accepted for new offers and activations.
  /// Embed this floor in a trusted host to protect first use and key rotation.
  /// Zero accepts unsequenced feeds until a sequenced policy is observed.
  /// Previously confirmed modules retain their normal recovery rules.
  final int minimumSequence;

  /// Selects data overlays instead of bytecode for the module contract.
  final bool overlays;

  /// Trusted absolute path to a local Zstandard executable, when available.
  final String? zstdPath;

  /// Optional host probe for available space in bytes.
  final Future<int> Function(Directory)? freeBytes;

  /// Free space to leave available in addition to the estimated operation
  /// size. A nonzero reserve requires [freeBytes]. Defaults to zero.
  final int reserveBytes;

  /// Require the exact installer offer to remain eligible online before
  /// download and after handoff preflight. Leave off for offline installs.
  final bool recheckInstallers;

  /// Require the same signed release online before code transfer and
  /// again before runner staging. Disabled for legacy offline workflows.
  final bool recheckAot;

  /// Optional nonnegative ceiling on the entire signed AOT patch in bytes.
  /// Refuse a larger patch before any payload request, including resumption.
  /// Zero disables code-only transfer. A native fallback still needs approval.
  /// This does not change the protocol limits or bound reconstructed images.
  final int? maxAotPatchBytes;

  /// Optional platform signature check before installer handoff.
  final Future<bool> Function(File)? installerTrust;

  /// Optional package metadata policy. Receives the absolute staged file
  /// path and its signed release version after [installerTrust] succeeds.
  final Future<bool> Function(String path, String version)? verifyPackage;

  /// Resolves each HTTPS GET through a trusted gateway. The URL must retain
  /// its origin and decoded path, adding only a nonempty query. The callback
  /// receives immutable Range and If-Range headers when applicable. It may
  /// run concurrently. Do not embed bucket credentials in the application.
  final Future<Uri> Function(Uri object, Map<String, String> headers)? presign;

  /// Retrieves private GitHub authorization on demand.
  final Future<String> Function()? accessToken;
  final http.Client _client;
  final bool _ownsClient;

  /// Explicit rollout bucket from 0 through 99, useful for repeatable tests.
  final int? cohort;

  /// Save a locator after staging an installer and reuse matching blocks
  /// when that version is running. Explicit reference files take precedence.
  /// Both hosts must opt in and share the same private storage directory.
  final bool reusePreviousInstaller;

  /// Retry count, maximum parallel requests and persistent cache budget in bytes.
  final int retries, parallelism, cacheBytes;
  final _cooldowns = <String, ({int status, DateTime until})>{};
  final _requests = <Completer<void>>{};

  /// Earliest UTC retry time requested by the primary feed origin, or null
  /// if no active cooldown is known. Resets when the instance is replaced.
  DateTime? get feedRetryAt {
    final until = _cooldowns[feed.origin]?.until;
    return until != null && until.isAfter(DateTime.now()) ? until : null;
  }

  /// Delay before an automatic check, at least [minimum]. If all configured
  /// feed origins are cooling down, wait for the first one to become usable.
  /// Does not account for host policies, paused checks or active operations.
  Duration nextCheckDelay([Duration minimum = Duration.zero]) {
    if (minimum.isNegative) throw ArgumentError.value(minimum, 'minimum');
    final primary = feedRetryAt;
    if (primary == null) return minimum;
    var first = primary;
    for (final mirror in mirrors) {
      final until = _cooldowns[mirror.origin]?.until;
      if (until == null) return minimum;
      if (until.isBefore(first)) first = until;
    }
    final wait = first.difference(DateTime.now());
    // Timer truncates fractional milliseconds. Round up to avoid waking early.
    return wait > minimum
        ? Duration(milliseconds: (wait.inMicroseconds + 999) ~/ 1000)
        : minimum;
  }

  /// Maximum wait for network operations.
  final Duration timeout;
  final _events = StreamController<UpdateEvent>.broadcast();
  Timer? _timer;
  int _scheduleId = 0;
  Completer<void>? _abort;
  bool _cancelled = false;
  // Host callbacks can start another kit operation, resetting _cancelled.
  // Keep earlier cancellations visible across those operation boundaries.
  int _cancelEpoch = 0;
  bool _canPause = false;
  bool _pauseRequested = false;
  bool _closed = false;
  bool _busy = false;
  Completer<void>? _draining;
  String? _trial;

  /// Pins release identity and verification keys. Choose feed, github or offlineDirectory.
  UpdateKit({
    required this.app,
    required this.channel,
    required this.target,
    required this.current,
    required this.abi,
    Uri? feed,
    List<Uri> mirrors = const [],
    this.github,
    this.offlineDirectory,
    required Directory storage,
    this.exclusiveStorage = false,
    this.sharedChunkStorage,
    required String publicKey,
    List<String> additionalPublicKeys = const [],
    Set<String> revokedPublicKeys = const {},
    this.minimumSequence = 0,
    this.overlays = false,
    this.zstdPath,
    this.freeBytes,
    this.reserveBytes = 0,
    this.installerTrust,
    this.verifyPackage,
    this.recheckInstallers = false,
    this.recheckAot = false,
    this.maxAotPatchBytes,
    this.accessToken,
    this.presign,
    this.cohort,
    this.retries = 2,
    this.parallelism = 3,
    this.cacheBytes = 0,
    this.reusePreviousInstaller = false,
    this.timeout = const Duration(seconds: 30),
    http.Client? client,
  }) : _revokedKeys = Set.unmodifiable(
         revokedPublicKeys.map((k) => base64Encode(base64Decode(k))),
       ),
       mirrors = List.unmodifiable(mirrors),
       feed =
           feed ??
           github?.api ??
           (offlineDirectory != null
               ? _OfflineClient.endpoint
               : throw ArgumentError(
                   'Choose an HTTPS feed, GitHub Releases or an offline directory',
                 )),
       _key = SimplePublicKey(
         base64Decode(publicKey),
         type: KeyPairType.ed25519,
       ),
       _additional = [
         for (final k in additionalPublicKeys)
           SimplePublicKey(base64Decode(k), type: KeyPairType.ed25519),
       ],
       _root = Directory(
         p.join(
           storage.path,
           sha256
               .convert(
                 utf8.encode(
                   jsonEncode([
                     app,
                     channel,
                     target,
                     current,
                     abi,
                     publicKey,
                     if (overlays) "overlay",
                   ]),
                 ),
               )
               .toString(),
         ),
       ),
       _client = offlineDirectory == null
           ? client ?? http.Client()
           : _OfflineClient(offlineDirectory, storage),
       _ownsClient = client == null {
    if (sharedChunkStorage case final cache?) {
      _require(
        exclusiveStorage && p.isAbsolute(cache.path),
        'Shared chunk storage requires an absolute path and exclusive storage',
      );
      if (offlineDirectory case final source?) {
        _OfflineClient.checkPaths(source.absolute.path, cache.path);
      }
    }
    if (offlineDirectory case final directory?) {
      _require(
        feed == null &&
            github == null &&
            mirrors.isEmpty &&
            client == null &&
            accessToken == null &&
            presign == null,
        'Offline sources cannot use network options',
      );
      _OfflineClient.checkPaths(directory.absolute.path, storage.absolute.path);
    }
    _version(current);
    if (maxAotPatchBytes != null && maxAotPatchBytes! < 0) {
      throw ArgumentError.value(maxAotPatchBytes, 'maxAotPatchBytes');
    }
    _require(minimumSequence >= 0, 'Invalid minimum release sequence');
    if ((Platform.isAndroid || Platform.isIOS) && !overlays) {
      throw UnsupportedError(
        'Use PlatformUpdates for store releases or enable data overlays',
      );
    }
    _require(
      reserveBytes >= 0 && (reserveBytes == 0 || freeBytes != null),
      'A nonnegative reserve requires a space probe when enabled',
    );
    _require(
      presign == null ||
          (github == null && accessToken == null && mirrors.isEmpty),
      'Use presigning only with a single HTTPS feed',
    );
    _require(
      mirrors.isEmpty ||
          (github == null &&
              accessToken == null &&
              mirrors.length <= 4 &&
              mirrors.every(
                (url) =>
                    url.scheme == 'https' &&
                    url.host.isNotEmpty &&
                    url.userInfo.isEmpty &&
                    !url.hasQuery &&
                    !url.hasFragment &&
                    url.path.endsWith('/'),
              )),
      'Use trusted public HTTPS mirror directories',
    );
    _require(
      _key.bytes.length == 32 &&
          _additional.length <= 4 &&
          _additional.every((k) => k.bytes.length == 32) &&
          (cohort == null || (cohort! >= 0 && cohort! < 100)),
      'Invalid key or cohort',
    );
    _require(
      parallelism >= 1 &&
          parallelism <= 8 &&
          cacheBytes >= 0 &&
          retries >= 0 &&
          retries <= 5 &&
          timeout > Duration.zero,
      'Invalid parallelism, retry count, cache size or timeout',
    );
    _require(feed == null || github == null, 'Choose only one feed source');
    _require(
      this.feed.scheme == 'https' &&
          this.feed.host.isNotEmpty &&
          this.feed.userInfo.isEmpty &&
          !this.feed.hasFragment &&
          !this.feed.hasQuery &&
          this.feed.pathSegments.isNotEmpty &&
          _filename.hasMatch(this.feed.pathSegments.last),
      'Use an HTTPS feed file',
    );
  }

  // Multiple contracts in one app isolate share one rollout assignment.
  // Only coalesce concurrent I/O so that later calls recheck disk state.
  static final _assignments = <String, Future<int>>{};

  /// Stable across restarts, ABI changes, channels and native upgrades.
  /// The bucket is local to this app and never travels with the request.
  Future<int> installationCohort() => _owner?.use(_cohort) ?? _cohort();

  Future<int> _cohort() async {
    if (cohort != null) return cohort!;
    final key = sha256.convert(utf8.encode(app));
    final parent = _root.parent;
    await parent.create(recursive: true);
    final path = p.join(await parent.resolveSymbolicLinks(), '$key.cohort');
    return _assignments.putIfAbsent(
      path,
      () => _readOrAssign(File(path)).whenComplete(() {
        _assignments.remove(path);
      }),
    );
  }

  static Future<int> _readOrAssign(File file) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      _require(
        type == FileSystemEntityType.file && await file.length() <= 2,
        'Invalid cohort file',
      );
      final raw = await file.readAsString();
      _require(RegExp(r'^[0-9]{1,2}$').hasMatch(raw), 'Invalid cohort');
      return int.parse(raw);
    }
    final bucket = Random.secure().nextInt(100);
    await _replaceLocal(file, File('${file.path}.tmp'), utf8.encode('$bucket'));
    return bucket;
  }

  UpdateEvent? _lastEvent;

  /// Most recent event, including events emitted before subscribing.
  UpdateEvent? get lastEvent => _lastEvent;

  /// Broadcast lifecycle events. Read lastEvent for initial state.
  Stream<UpdateEvent> get events => _events.stream;

  void _emit(
    Phase phase, {
    String? version,
    int received = 0,
    int total = 0,
    int transferred = 0,
    int bytesPerSecond = 0,
    Object? error,
    Update? update,
  }) {
    if (!_closed) {
      _events.add(
        _lastEvent = (
          phase: phase,
          version: version,
          received: received,
          total: total,
          transferred: transferred,
          bytesPerSecond: bytesPerSecond,
          error: error,
          update: update,
        ),
      );
    }
  }

  Future<T> _run<T>(Future<T> Function() body) async {
    if (_closed || _busy) throw StateError('Updater closed or busy');
    _busy = true;
    _cancelled = false;
    try {
      Future<T> run() async {
        await _root.create(recursive: true);
        await _requireDirectory(_root);
        return body();
      }

      return await (_owner?.use(run) ?? run());
    } on DownloadPaused catch (pause) {
      _emit(
        Phase.cancelled,
        error: pause,
        update: pause.update,
        version: pause.update.release.version,
        received: pause.received,
        transferred: pause.transferred,
        bytesPerSecond: pause.bytesPerSecond,
        total: pause.update.artifact!.size,
      );
      rethrow;
    } catch (e) {
      _emit(
        e is http.RequestAbortedException ? Phase.cancelled : Phase.failed,
        error: e,
      );
      rethrow;
    } finally {
      _abort = null;
      _pauseRequested = false;
      _canPause = false;
      _busy = false;
      _draining?.complete();
      _draining = null;
    }
  }

  /// True for a partial ordinary transfer with a strong ETag or HTTP date.
  /// Locally reconstructed chunks and native store flows cannot be paused.
  bool get canPauseDownload => _canPause && !_closed && !_cancelled;

  /// Stops the active download while retaining a validated resume marker.
  /// False leaves the operation unchanged. On success the download future
  /// throws [DownloadPaused] and emits [Phase.cancelled] with that error.
  /// The next download of the same asset, even if scheduled, can resume.
  bool pauseDownload() {
    if (!canPauseDownload) return false;
    _pauseRequested = true;
    cancel();
    return true;
  }

  /// Requests cancellation of active transfers without closing the client.
  void cancel() {
    _cancelEpoch++;
    _cancelled = true;
    _abortRequests();
    final abort = _abort;
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  // A failed parallel range also aborts its siblings, leaving the outer
  // operation eligible for a verified full download or a transport retry.
  void _abortRequests() {
    for (final request in _requests) {
      if (!request.isCompleted) request.complete();
    }
  }

  /// Stops scheduling and releases owned resources. A supplied HTTP client stays open.
  void dispose() {
    if (_closed) return;
    _closed = true;
    stop();
    cancel();
    _owner?.close().ignore();
    if (_ownsClient) _client.close();
    unawaited(_events.close());
  }

  /// Disposes immediately, then waits for the operation lock to be released.
  /// Await this before deleting or reusing the kit's storage. Operation
  /// failures stay on their original futures. Host callbacks must return
  /// before shutdown can settle, so use [dispose] inside such callbacks.
  Future<void> close() {
    dispose();
    final owner = _owner;
    if (!_busy) return owner?.close() ?? Future<void>.value();
    final done = (_draining ??= Completer<void>()).future;
    if (owner == null) return done;
    return done.then((_) => owner.close());
  }

  /// Waits at least [every] after each completed check and optional transfer.
  /// Server cooldowns defer polling while all feed origins are unavailable.
  /// Periodic failures go to events. Manual checks still throw to the caller.
  /// [maxAutoDownloadBytes] limits payload bytes per scheduled download.
  /// If the estimated transfer exceeds it, the offer remains available.
  /// [reuseFrom] optionally provides local bytes for differential transfers.
  void schedule({
    Duration every = const Duration(hours: 6),
    bool immediately = true,
    bool autoDownload = false,
    int? maxAutoDownloadBytes,
    File? reuseFrom,
  }) {
    if (maxAutoDownloadBytes != null && maxAutoDownloadBytes < 0) {
      throw ArgumentError.value(maxAutoDownloadBytes, 'maxAutoDownloadBytes');
    }
    if (_closed || every.inMilliseconds < 1) {
      throw StateError('Invalid schedule');
    }
    stop();
    final id = _scheduleId;
    Future<void> tick() async {
      if (_closed || id != _scheduleId) return;
      try {
        if (_busy || _trial != null || nextCheckDelay() > Duration.zero) return;
        final update = await check();
        if (!autoDownload ||
            update == null ||
            update.kind == UpdateKind.sparkle) {
          return;
        }
        bool stopped() => _closed || _cancelled || id != _scheduleId;
        if (stopped()) return;
        final limit = maxAutoDownloadBytes;
        if (limit != null && update.artifact!.size > limit) {
          final estimate = await estimateDownload(update, reuseFrom: reuseFrom);
          if (stopped() || estimate.bytes > limit) return;
        }
        await download(update, reuseFrom: reuseFrom, maxTransferBytes: limit);
      } catch (_) {
        /* reported by _run */
      } finally {
        if (!_closed && id == _scheduleId) {
          _timer = Timer(nextCheckDelay(every), () => unawaited(tick()));
        }
      }
    }

    if (immediately) {
      unawaited(tick());
    } else {
      _timer = Timer(nextCheckDelay(every), () => unawaited(tick()));
    }
  }

  /// Stops future checks and prevents a pending check from starting a
  /// transfer. Use [cancel] to abort work that has already started.
  void stop() {
    _scheduleId++;
    _timer?.cancel();
    _timer = null;
  }

  File _file(String name) => File(p.join(_root.path, name));
  File get _state => _file('state.json');
  // Bound the journal before parsing and before replacement. A torn record
  // must never be mistaken for a first run or trigger object collection.
  static const _journalLimit = 4 * _manifestLimit;

  void _validateJournal(Map<String, String> state) {
    const versions = {'floor', 'skip', 'staged'};
    const objects = {
      'active',
      'previous',
      'trial',
      'pending',
      'installer',
      'rejected',
    };
    for (final entry in state.entries) {
      if (versions.contains(entry.key)) {
        _version(entry.value);
      } else {
        _require(
          objects.contains(entry.key) && _digest.hasMatch(entry.value),
          'Invalid journal entry',
        );
      }
    }
    final choices = ['installer', 'pending', 'trial'].where(state.containsKey);
    final floor = state['floor'];
    final staged = state['staged'];
    _require(
      choices.length <= 1 &&
          (choices.isEmpty ||
              (staged != null &&
                  _version(staged) > _version(floor ?? current))) &&
          (floor == null || _version(floor) > _version(current)) &&
          (floor != null ||
              !(state.containsKey('active') ||
                  state.containsKey('previous'))) &&
          (state['previous'] == null || state['previous'] != state['active']),
      'Conflicting update journal',
    );
  }

  Future<Map<String, String>> _read() async {
    final type = await FileSystemEntity.type(_state.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return {};
    _require(
      type == FileSystemEntityType.file &&
          await _state.length() <= _journalLimit,
      'Invalid journal file',
    );
    final data = jsonDecode(await _state.readAsString());
    if (data is! Map<String, dynamic> || data.values.any((v) => v is! String)) {
      throw const FormatException('Invalid journal structure');
    }
    final state = Map<String, String>.from(data);
    _validateJournal(state);
    return state;
  }

  Future<void> _write(Map<String, String> state) async {
    _validateJournal(state);
    final bytes = utf8.encode(jsonEncode(state));
    _require(bytes.length <= _journalLimit, 'Oversized journal');
    await _replaceLocal(_state, _file('state.tmp'), bytes);
    // A journal transition (including skip) need not concern a partially
    // transferred release. Leave resumable downloads to transfer cleanup.
    const managed = {
      '.evc',
      '.overlay',
      '.exe',
      '.msix',
      '.AppImage',
      '.deb',
      '.rpm',
      '.json',
      '.tmp',
    };
    try {
      await for (final item in _root.list(followLinks: false)) {
        if (item is! File || !managed.contains(p.extension(item.path))) {
          continue;
        }
        final id = p.basenameWithoutExtension(item.path);
        if (_digest.hasMatch(id) && !state.containsValue(id)) {
          await item.delete();
        }
      }
    } on FileSystemException {
      // A busy file can be collected on the next transition.
    }
  }

  /// Suppresses automatic prompts for one optional version.
  Future<void> skip(String version) => _run(() async {
    _version(version);
    await _write(
      await _read()
        ..['skip'] = version,
    );
  });

  Future<Release> _authenticate(String envelope) async {
    for (final key in _additional) {
      if (_revokedKeys.contains(base64Encode(key.bytes))) continue;
      try {
        return await Release.verify(envelope, key);
      } on FormatException {
        continue;
      }
    }
    _require(
      !_revokedKeys.contains(base64Encode(_key.bytes)),
      'Signer no longer trusted',
    );
    return Release.verify(envelope, _key);
  }

  bool _compatible(Release r) =>
      r.abi == abi &&
      (r.baseline == null || r.baseline == current) &&
      r.module!.name.endsWith(overlays ? '.overlay' : '.evc');

  Future<Release?> _policy() async => (await _readPolicy())?.release;

  Future<void> _storePolicy(String name, String wire) async {
    await _replaceLocal(_file(name), _file('$name.pending'), utf8.encode(wire));
  }

  // The two signed copies normally have identical bytes. A crash may split
  // them across consecutive policies. Never restore an older revocation list.
  Future<({Release release, String wire})?> _readPolicy() async {
    final records = <String, String>{};
    const copies = ['policy.json', 'policy.mirror'];
    var present = false;
    for (final name in copies) {
      final file = _file(name);
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) continue;
      present = true;
      if (type != FileSystemEntityType.file) continue;
      try {
        if (await file.length() > _manifestLimit) continue;
        records[name] = await file.readAsString();
      } on FormatException {
        // Invalid text can be repaired. Propagate I/O failures instead,
        // since an unreadable copy may contain a newer withdrawal.
      }
    }
    if (!present) return null;
    ({Release release, String wire})? best;
    for (final wire in records.values.toSet()) {
      late Release policy;
      try {
        policy = await _authenticate(wire);
      } on FormatException {
        continue;
      }
      _require(
        policy.app == app &&
            policy.target == target &&
            policy.channel == channel &&
            policy.sequence > 0,
        'Wrong policy',
      );
      if (best != null) {
        final other = best.release;
        _require(
          other.sequence != policy.sequence,
          'Conflicting release policy',
        );
        final newer = policy.sequence > other.sequence;
        _require(
          newer
              ? policy.revoked.containsAll(other.revoked)
              : other.revoked.containsAll(policy.revoked),
          'Inconsistent revocations',
        );
        if (!newer) continue;
      }
      best = (release: policy, wire: wire);
    }
    if (best == null) throw const FormatException('No valid local policy');
    for (final name in copies) {
      if (records[name] == best.wire) continue;
      // Repair is optional for read-only hosts. A policy update still
      // requires both writes before a newly checked offer is returned.
      try {
        await _storePolicy(name, best.wire);
      } on FileSystemException {
        // Keep using the authenticated copy.
      }
    }
    return best;
  }

  Future<void> _rememberPolicy(Release release, String wire) async {
    final stored = await _readPolicy();
    if (stored != null) {
      final old = stored.release;
      _require(
        release.sequence >= old.sequence &&
            release.revoked.containsAll(old.revoked),
        'Stale release policy',
      );
      if (release.sequence == old.sequence) {
        _require(wire == stored.wire, 'Conflicting release policy');
        return;
      }
    }
    if (release.sequence > 0) {
      await _storePolicy('policy.json', wire);
      await _storePolicy('policy.mirror', wire);
      // A repeated check of the same export must not make it look newer.
      // Local observation metadata is informational and never permits use.
      try {
        await _storePolicy(
          'policy.observed',
          jsonEncode({
            'digest': sha256.convert(utf8.encode(wire)).toString(),
            'time': DateTime.now().toUtc().toIso8601String(),
            'offline': offlineDirectory != null,
          }),
        );
      } on FileSystemException {
        // The authenticated policy is already durable in both copies.
      }
    }
  }

  Future<bool> _permitted(Release release, {bool activating = false}) async {
    if (activating && release.sequence < minimumSequence) return false;
    final latest = await _policy();
    if (latest == null) return release.sequence == 0;
    if (latest.sequence < release.sequence ||
        latest.revoked.contains(release.version)) {
      return false;
    }
    return !activating ||
        (latest._sameRelease(release) &&
            await installationCohort() < latest.rollout);
  }

  Future<Release> _verify(String envelope) async {
    final release = await _authenticate(envelope);
    _require(
      release.app == app &&
          release.channel == channel &&
          release.target == target &&
          _version(release.version) > _version(current),
      'Release is not for this host',
    );
    return release;
  }

  String _id(Release release) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            release.version,
            release.module?.digest,
            release.installer?.digest,
            release.abi,
          ]),
        ),
      )
      .toString();

  Future<Release> _cached(String id) async {
    final file = _file('$id.json');
    _require(
      await FileSystemEntity.type(file.path, followLinks: false) ==
              FileSystemEntityType.file &&
          await file.length() <= _manifestLimit,
      'Invalid cached release file',
    );
    final release = await _verify(await file.readAsString());
    _require(_id(release) == id, 'Wrong cached release');
    return release;
  }

  UpdateKind? _select(Release release, Map<String, String> state) {
    if (release.module != null &&
        _compatible(release) &&
        _id(release) != state['rejected']) {
      return UpdateKind.module;
    }
    // Even an accidentally configured desktop target must not select a
    // native installer on a store-managed mobile device.
    if (Platform.isIOS || Platform.isAndroid) return null;
    if (release.sparkle) return UpdateKind.sparkle;
    if (release.installer != null) return UpdateKind.installer;
    return null;
  }

  /// Verifies the feed and selects an eligible offer. Manual checks bypass skips.
  Future<Update?> check({bool manual = false}) =>
      _run(() => _check(manual: manual));

  Future<Update?> _check({
    required bool manual,
    bool restoreInstaller = true,
  }) async {
    _emit(Phase.checking);
    final source = await _locate();
    if (source == null) {
      _emit(Phase.current);
      return null;
    }
    final envelope = await _readRemote(
      source.assets[github?.manifest] ?? source.url,
      _manifestLimit,
    );
    final release = await _authenticate(envelope);
    _require(
      (source.version == null || release.version == source.version) &&
          release.app == app &&
          release.channel == channel &&
          release.target == target,
      'Wrong feed',
    );
    _require(
      release.sequence >= minimumSequence,
      'Release below host minimum sequence',
    );
    await _rememberPolicy(release, envelope);
    final state = await _read();
    final kind = _select(release, state);
    if (release.revoked.contains(release.version) ||
        _version(release.version) <= _version(state['floor'] ?? current) ||
        _version(release.version) < _version(state['staged'] ?? current) ||
        await installationCohort() >= release.rollout ||
        (!release.requiredAt(DateTime.now()) &&
            !manual &&
            state['skip'] == release.version) ||
        kind == null) {
      _emit(Phase.current);
      return null;
    }
    var ready = false;
    if (restoreInstaller &&
        kind == UpdateKind.installer &&
        state['installer'] == _id(release)) {
      try {
        final staged = await _installer();
        ready = staged != null && staged.release._sameRelease(release);
      } on FormatException {
        // A damaged staged installer may be replaced after fresh consent.
      } on FileSystemException {
        // A local read failure cannot establish that an installer is ready.
      }
    }
    final update = Update._(
      release,
      kind,
      envelope,
      source.url.resolve("."),
      source.assets,
      installerReady: ready,
    );
    var saved = 0;
    final artifact = update.artifact;
    if (!ready && artifact != null && kind != UpdateKind.sparkle) {
      saved = await _savedBytes(_id(release), artifact);
    }
    if (_closed || _cancelled) throw http.RequestAbortedException(feed);
    _emit(
      Phase.available,
      version: release.version,
      update: update,
      received: saved,
      total: saved == 0 ? 0 : artifact!.size,
    );
    return update;
  }

  Future<void> _fetch(
    Uri url,
    int limit,
    FutureOr<void> Function(List<int>) consume, {
    _TransferMeter? meter,
    int? offset,
    int? size,
    String? ifRange,
    Future<void> Function(Map<String, String>)? onHeaders,
  }) async {
    var received = 0;
    for (final location in [
      url,
      for (final base in mirrors) base.resolve(url.pathSegments.last),
    ]) {
      meter?.budget?.reserve(limit);
      try {
        await _fetchOne(
          location,
          limit,
          (bytes) {
            received += bytes.length;
            if (meter != null) meter.transferred += bytes.length;
            return consume(bytes);
          },
          offset: offset,
          size: size,
          ifRange: ifRange,
          onHeaders: onHeaders,
        );
        return;
      } catch (e) {
        if (received > 0 ||
            !_temporary(e) ||
            _cancelled ||
            mirrors.isEmpty ||
            location == mirrors.last.resolve(url.pathSegments.last)) {
          rethrow;
        }
      } finally {
        meter?.budget?.release(limit - received);
      }
    }
  }

  Future<void> _fetchOne(
    Uri url,
    int limit,
    FutureOr<void> Function(List<int>) consume, {
    int? offset,
    int? size,
    String? ifRange,
    Future<void> Function(Map<String, String>)? onHeaders,
  }) async {
    if (_cancelled) throw http.RequestAbortedException(url);
    final cooldown = _cooldowns[url.origin];
    if (cooldown != null && cooldown.until.isAfter(DateTime.now())) {
      throw _TransientHttp(
        cooldown.status,
        url,
        cooldown.until,
        fromCooldown: true,
      );
    }
    final abort = Completer<void>();
    _requests.add(abort);
    try {
      final range = offset == null ? null : '$offset-${offset + limit - 1}';
      final transferHeaders = <String, String>{
        if (offset != null) 'Range': 'bytes=$range',
        'If-Range': ?ifRange,
      };
      final signer = presign;
      final destination = signer == null
          ? url
          : await _signedGet(url, signer, transferHeaders, abort);
      final request = http.AbortableRequest(
        'GET',
        destination,
        abortTrigger: abort.future,
      )..headers.addAll(transferHeaders);
      if (signer != null) request.followRedirects = false;
      final token = accessToken;
      final githubAsset =
          github != null && url.path.startsWith('${feed.path}/assets/');
      if (github != null && url.path == feed.path) {
        request.headers['Accept'] = 'application/vnd.github+json';
        request.followRedirects = false;
      }
      if (token != null) {
        _require(url.origin == feed.origin, 'Invalid authentication scope');
        request.followRedirects = false;
        final String value;
        try {
          value = await Future.any<String>([
            token(),
            abort.future.then((_) => throw http.RequestAbortedException(url)),
          ]).timeout(timeout);
        } on Object catch (error) {
          _assetError(error, url);
        }
        if (abort.isCompleted) throw http.RequestAbortedException(url);
        _require(
          value.isNotEmpty && !value.contains(RegExp(r'[^!-~]')),
          'Invalid access token',
        );
        request.headers['Authorization'] = 'Bearer $value';
        if (githubAsset) {
          request.headers['Accept'] = 'application/octet-stream';
        }
      }
      Future<http.StreamedResponse> send(http.AbortableRequest request) async {
        if (abort.isCompleted) throw http.RequestAbortedException(url);
        // Even a custom client that ignores abortTrigger may return headers
        // later. Dispose the orphaned stream without contacting a redirect.
        final response = _client.send(request).then((response) async {
          if (abort.isCompleted) {
            discardBody(response);
            throw http.RequestAbortedException(url);
          }
          return response;
        });
        return Future.any<http.StreamedResponse>([
          response,
          abort.future.then((_) => throw http.RequestAbortedException(url)),
        ]).timeout(timeout);
      }

      Future<http.StreamedResponse> sendPrivate(
        http.AbortableRequest request,
      ) async {
        try {
          return await send(request);
        } on Object catch (error) {
          _assetError(error, url);
        }
      }

      final authenticated = signer != null || token != null;
      var response = authenticated
          ? await sendPrivate(request)
          : await send(request);
      final redirected =
          token != null && githubAsset && response.statusCode == 302;
      if (redirected) {
        discardBody(response);
        final location = Uri.tryParse(response.headers['location'] ?? '');
        if (location == null ||
            location.scheme != 'https' ||
            location.userInfo.isNotEmpty ||
            location.hasFragment ||
            !location.host.endsWith('.githubusercontent.com')) {
          throw const FormatException('Invalid GitHub redirect');
        }
        final asset = http.AbortableRequest(
          'GET',
          location,
          abortTrigger: abort.future,
        )..followRedirects = false;
        asset.headers.addAll(transferHeaders);
        response = await sendPrivate(asset);
      }
      final headers = {
        for (final e in response.headers.entries) e.key.toLowerCase(): e.value,
      };
      final code = response.statusCode;
      final now = DateTime.now().toUtc();
      var resume = retryDeadline(headers, now);
      if (github != null &&
          !redirected &&
          url.origin == feed.origin &&
          (code == 403 || code == 429)) {
        resume = _githubRetryAt(headers, code, now, resume);
      }
      if (code == 429 ||
          (code == 403 && github != null && resume != null) ||
          code == 408 ||
          code == 502 ||
          code == 503 ||
          code == 504 ||
          code == 500) {
        discardBody(response);
        if (resume != null &&
            resume.isAfter(_cooldowns[url.origin]?.until ?? now)) {
          _cooldowns[url.origin] = (status: code, until: resume);
        }
        final deadline = _cooldowns[url.origin]?.until;
        throw _TransientHttp(
          code,
          url,
          deadline != null && deadline.isAfter(now) ? deadline : null,
        );
      }
      if (offset != null &&
          (response.statusCode != 206 ||
              (ifRange != null && _validator(headers) != ifRange) ||
              headers['content-range'] != 'bytes $range/$size')) {
        discardBody(response);
        throw const _RangeUnavailable();
      }
      if ((offset == null && response.statusCode != 200) ||
          (response.contentLength ?? 0) > limit) {
        discardBody(response);
        if (code == 404 || code == 410) throw _MissingFile(code, url);
        throw UpdateHttpException._(
          code,
          url,
          oversized: (response.contentLength ?? 0) > limit,
        );
      }
      try {
        await onHeaders?.call(headers);
      } catch (_) {
        discardBody(response);
        rethrow;
      }
      int count = 0;
      final body = authenticated
          ? response.stream.handleError((Object e) => _assetError(e, url))
          : response.stream;
      await consumeBody(body, url, abort, (chunk) {
        if (chunk.isEmpty) return Future<void>.value();
        count += chunk.length;
        _require(count <= limit, 'Download too large');
        return consume(chunk);
      }, idleTimeout: timeout);
      if (abort.isCompleted) throw http.RequestAbortedException(url);
      if (offset != null) _require(count == limit, 'Truncated range response');
    } finally {
      if (!abort.isCompleted) abort.complete();
      _requests.remove(abort);
    }
  }

  Future<T> _readInWorker<T>(FileRead<T> read) async {
    if (_closed || _cancelled) throw http.RequestAbortedException(feed);
    final abort = Completer<void>();
    _requests.add(abort);
    try {
      return await runFileRead(read, abort);
    } finally {
      _requests.remove(abort);
    }
  }

  Future<bool> _valid(File file, Artifact asset) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != asset.size) {
      return false;
    }
    final path = file.path;
    final digest = asset.digest;
    if (asset.size < 1024 * 1024) return _hashFile(path, digest);
    return _readInWorker((check) => _hashFile(path, digest, check));
  }

  Future<Map<int, int>> _planBlocks(Artifact asset, File seed) async {
    final path = seed.path;
    final blocks = asset.blocks;
    try {
      return await _readInWorker((check) => _seedOffsets(path, blocks, check));
    } on FileSystemException {
      return {};
    }
  }

  Future<void> _reconstruct(
    Artifact asset,
    Uri url,
    File seed,
    _TransferMeter meter,
    Future<void> Function(List<int>) append,
  ) async {
    final reusable = await _planBlocks(asset, seed);
    final RandomAccessFile input;
    try {
      if (_cancelled) throw http.RequestAbortedException(url);
      if (reusable.isEmpty) return;
      input = await seed.open();
    } on FileSystemException {
      // The optional local seed disappeared or is no longer readable.
      return;
    }
    try {
      for (int i = 0; i < asset.blocks.length;) {
        final start = i * Artifact.blockSize;
        if (reusable.containsKey(i)) {
          final length = min(Artifact.blockSize, asset.size - start);
          final Uint8List bytes;
          try {
            await input.setPosition(reusable[i]!);
            bytes = await input.read(length);
          } on FileSystemException {
            throw const _RangeUnavailable();
          }
          if (bytes.length != length) throw const _RangeUnavailable();
          await append(bytes);
          i++;
        } else {
          while (i < asset.blocks.length && !reusable.containsKey(i)) {
            i++;
          }
          final end = i == asset.blocks.length
              ? asset.size
              : i * Artifact.blockSize;
          await _fetch(
            url,
            end - start,
            append,
            meter: meter,
            offset: start,
            size: asset.size,
          );
        }
      }
    } finally {
      await input.close();
    }
  }

  // Compare using subtraction to avoid overflowing with a large reserve.
  Future<int> _budget(Directory volume) async {
    final available = await freeBytes!(volume);
    return available < reserveBytes ? 0 : available - reserveBytes;
  }

  /// Supply the previous installer or current AppImage to reuse signed blocks.
  /// Set [maxTransferBytes] to refuse payload GETs over a remaining budget,
  /// including retries and full-file fallback. Zero permits local reuse only.
  /// Metadata and protocol overhead are excluded. A refused request throws
  /// [TransferLimitException] without staging the update.
  /// Set [useDifferential] to false to skip chunk and block reconstruction
  /// after a failed range attempt. Ordinary HTTP resumption remains enabled.
  Future<void> download(
    Update update, {
    File? reuseFrom,
    int? maxTransferBytes,
    bool useDifferential = true,
  }) => _run(() async {
    final budget = maxTransferBytes == null
        ? null
        : _TransferBudget(maxTransferBytes);
    final offer = recheckInstallers && update.kind == UpdateKind.installer
        ? await _recheckInstaller(update.release)
        : update;
    await _download(
      offer,
      reuseFrom: reuseFrom,
      budget: budget,
      useDifferential: useDifferential,
    );
  });

  Future<Update> _recheckInstaller(Release expected) async {
    final refreshed = await _check(manual: true, restoreInstaller: false);
    if (_cancelled || _closed) throw http.RequestAbortedException(feed);
    if (refreshed == null ||
        refreshed.kind != UpdateKind.installer ||
        !refreshed.release._sameRelease(expected)) {
      throw StateError('Installer offer changed. Check for updates again');
    }
    return refreshed;
  }

  Future<({Release release, Map<String, String> state})> _verifyDownload(
    Update update,
  ) async {
    final release = await _verify(update._envelope);
    final state = await _read();
    _require(
      (github?._owns(update._directory, release.version) ??
              (update._directory == feed.resolve("."))) &&
          _select(release, state) == update.kind &&
          await _permitted(release, activating: true) &&
          update.kind != UpdateKind.sparkle &&
          release.rollout > await installationCohort() &&
          _trial == null &&
          !state.containsKey('trial') &&
          _version(release.version) >= _version(state['staged'] ?? current) &&
          _version(release.version) > _version(state['floor'] ?? current),
      'Stale or incompatible update',
    );
    return (release: release, state: state);
  }

  Future<void> _download(
    Update update, {
    File? reuseFrom,
    _TransferBudget? budget,
    bool useDifferential = true,
  }) async {
    final (:release, :state) = await _verifyDownload(update);
    final asset = update.artifact!;
    final id = _id(release);
    final destination = _file('$id${p.extension(asset.name)}');
    final meter = await _valid(destination, asset)
        ? null
        : await _transfer(
            update,
            id,
            destination,
            useDifferential ? await _installerSeed(update, reuseFrom) : null,
            budget: budget,
            useDifferential: useDifferential,
          );
    if (_cancelled) throw http.RequestAbortedException(feed);
    await _replaceLocal(
      _file('$id.json'),
      _file('$id.tmp'),
      utf8.encode(update._envelope),
    );
    state.remove('pending');
    state.remove('installer');
    state['staged'] = release.version;
    state[update.kind == UpdateKind.module ? 'pending' : 'installer'] = id;
    await _write(state);
    if (reusePreviousInstaller && update.kind == UpdateKind.installer) {
      await _rememberInstaller(release);
    }
    _emit(
      Phase.ready,
      version: release.version,
      update: update,
      total: asset.size,
      received: asset.size,
      transferred: meter?.transferred ?? 0,
      bytesPerSecond: meter?.speed ?? 0,
    );
  }

  /// Validates stored modules and restores the previous one after an interrupted trial.
  Future<LoadedModule<T>?> boot<T>(
    FutureOr<T> Function(Uint8List bytes) decode,
  ) => _run(() => _boot(decode));

  /// Decode verified data and present it under the same operation lock.
  /// Return from [present] only after the host has rendered and checked
  /// the change. Trials are then revalidated and confirmed automatically.
  /// If presentation or confirmation fails, reject the trial and always
  /// call [restore] to undo host changes before propagating the error.
  /// An already confirmed module stays confirmed on presentation errors.
  ///
  /// Do not call other operations on this kit from the callbacks. Keep
  /// decoding free of side effects and make restoration safe to repeat.
  /// Returns the selected version or null when boot found no valid module.
  Future<String?> activateModule<T>({
    required FutureOr<T> Function(Uint8List bytes) decode,
    required Future<void> Function(LoadedModule<T> module) present,
    required Future<void> Function() restore,
  }) => _run(() async {
    final module = await _boot(decode);
    if (module == null) return null;
    var entered = false;
    try {
      if (_closed || _cancelled) throw http.RequestAbortedException(feed);
      entered = true;
      await present(module);
      if (_closed || _cancelled) throw http.RequestAbortedException(feed);
      if (module.trial) await _finishTrial(true);
      return module.version;
    } catch (_) {
      try {
        if (module.trial) await _finishTrial(false);
      } finally {
        if (entered) await restore();
      }
      rethrow;
    }
  });

  Future<LoadedModule<T>?> _boot<T>(
    FutureOr<T> Function(Uint8List bytes) decode,
  ) async {
    if (_trial != null) {
      throw StateError('Confirm or reject the running trial first');
    }
    final state = await _read();
    if (_cancelled || _closed) throw http.RequestAbortedException(feed);
    if (state.containsKey('trial')) {
      state['rejected'] = state.remove('trial')!;
      await _write(state);
      _emit(Phase.rollback);
    }
    for (final slot in ['pending', 'active', 'previous']) {
      final id = state[slot];
      if (id == null) continue;
      final trial = slot == 'pending';
      var entered = false;
      late Release release;
      late T value;
      try {
        release = await _cached(id);
        // The same bytes may be reissued under an eligible newer policy.
        // Keep this candidate pending without recording a failed trial.
        if (trial && release.sequence < minimumSequence) continue;
        final asset = release.module!;
        _require(
          _compatible(release) &&
              await _permitted(release, activating: trial) &&
              (!trial ||
                  _version(release.version) >
                      _version(state['floor'] ?? current)),
          'Invalid cached module',
        );
        final file = _file('$id${p.extension(asset.name)}');
        _require(
          await FileSystemEntity.type(file.path, followLinks: false) ==
                  FileSystemEntityType.file &&
              await file.length() == asset.size,
          'Invalid module length',
        );
        final Uint8List bytes;
        if (asset.size >= 1024 * 1024) {
          bytes = await _readInWorker(
            _readPayload(file.path, asset.size, asset.digest),
          );
        } else {
          bytes = await file.readAsBytes();
          _require(
            bytes.length == asset.size &&
                sha256.convert(bytes).toString() == asset.digest,
            'Damaged module',
          );
        }
        if (_cancelled || _closed) throw http.RequestAbortedException(feed);
        // Only consume a trial immediately before control reaches host code.
        // A busy disk during verification says nothing about module health.
        if (trial) {
          state['trial'] = state.remove(slot)!;
          await _write(state);
        }
        entered = true;
        value = await decode(bytes);
      } catch (e) {
        if (!entered &&
            (e is FileSystemException ||
                e is OutOfMemoryError ||
                e is http.RequestAbortedException)) {
          rethrow;
        }
        state.remove(trial && state.containsKey('trial') ? 'trial' : slot);
        state['rejected'] = id;
        await _write(state);
        _emit(Phase.rollback, error: e);
        continue;
      }
      if (trial) {
        _trial = id;
      } else if (slot == 'previous') {
        state['active'] = state.remove(slot)!;
        await _write(state);
      }
      _emit(trial ? Phase.trial : Phase.active, version: release.version);
      return (value: value, version: release.version, trial: trial);
    }
    return null;
  }

  /// Marks the active trial healthy after rendering and initializing storage.
  Future<void> confirm() => _run(() => _finishTrial(true));

  /// Rejects a trial so the next boot can recover the previous module.
  Future<void> reject() => _run(() => _finishTrial(false));

  Future<void> _finishTrial(bool accept) async {
    final state = await _read();
    final id = _trial;
    if (id == null || state.remove('trial') != id) {
      throw StateError('No matching trial');
    }
    final release = accept ? await _cached(id) : null;
    if (release != null) {
      final asset = release.module;
      _require(
        asset != null &&
            _compatible(release) &&
            await _permitted(release, activating: true) &&
            await _valid(_file('$id${p.extension(asset.name)}'), asset),
        'Trial changed or was withdrawn before confirmation',
      );
      if (_closed || _cancelled) throw http.RequestAbortedException(feed);
      if (state.containsKey('active')) state['previous'] = state['active']!;
      state['active'] = id;
      state['floor'] = release.version;
    } else {
      state['rejected'] = id;
    }
    await _write(state);
    _trial = null;
    _emit(accept ? Phase.active : Phase.rollback, version: release?.version);
  }
}

class _RangeUnavailable implements Exception {
  const _RangeUnavailable();
}
