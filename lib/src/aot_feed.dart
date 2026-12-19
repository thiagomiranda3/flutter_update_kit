// Explicit opt-in: ordinary clients continue to use the native fallback.
// Feed verification covers delivery. The independent runner key covers code.
part of 'core.dart';

/// Bounded transport for a signed code-only update before the next launch.
extension CodePushFeed on UpdateKit {
  /// Whether this host can prefer the patch to the ordinary native offer.
  /// [current] denotes the exact bundled baseline. [runningVersion] is the
  /// code actually executing, including any previously confirmed patch.
  bool canStageAot(Update update, {required String runningVersion}) {
    final release = update.release;
    final patch = release.aot;
    return !Platform.isAndroid &&
        !Platform.isIOS &&
        patch != null &&
        release.target == target &&
        release.app == app &&
        release.channel == channel &&
        release.baseline == current &&
        release.abi == abi &&
        _version(runningVersion) >= _version(current) &&
        _version(runningVersion) < _version(release.version) &&
        (release.installer == null || patch.size < release.installer!.size);
  }

  Future<bool> _allowedAot(Release release) async {
    final policy = await _policy();
    return policy != null &&
        policy._sameRelease(release) &&
        !policy.revoked.contains(release.version) &&
        await installationCohort() < policy.rollout;
  }

  /// Download and verify a code patch, then invoke the trusted host staging
  /// callback. This never runs code or quits. The callback must verify the
  /// runner signature and base again, e.g. MacAotUpdates.stage. Returns false
  /// before transfer for incompatible builds. On rejection or network failure,
  /// the caller can still request the original native offer after a fresh check.
  Future<bool> stageAot(
    Update update, {
    required String runningVersion,
    required Future<void> Function(Uint8List bytes) stage,
  }) => _run(() async {
    final release = await _verify(update._envelope);
    if (!canStageAot(update, runningVersion: runningVersion)) return false;
    final state = await _read();
    _require(
      (github?._owns(update._directory, release.version) ??
              (update._directory == feed.resolve('.'))) &&
          _select(release, state) == update.kind &&
          _trial == null &&
          !['pending', 'trial', 'installer'].any(state.containsKey) &&
          _version(release.version) > _version(state['floor'] ?? current) &&
          await _allowedAot(release),
      'Incompatible or superseded AOT offer',
    );
    final patch = release.aot!;
    final free = freeBytes;
    if (free != null && await free(_root) < patch.size) {
      throw const FileSystemException('Insufficient AOT download space');
    }
    final id = 'aot-${patch.digest}';
    final file = _file('$id.aot');
    try {
      await _transfer(update, id, file, null, alternate: patch);
      final bytes = await _readAot(file, patch);
      _require(await _allowedAot(release), 'AOT policy changed');
      if (_cancelled || _closed) throw http.RequestAbortedException(feed);
      await stage(bytes);
      _emit(
        Phase.ready,
        version: release.version,
        update: Update._(
          release,
          update.kind,
          update._envelope,
          update._directory,
          update._assets,
          stagedAot: true,
        ),
      );
      return true;
    } finally {
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // The native handoff result takes precedence over scratch cleanup.
      }
    }
  });
}

// Do not allocate an unbounded buffer or hash the executable on the UI isolate.
Future<Uint8List> _readAot(File file, Artifact patch) => Isolate.run(() async {
  final bytes = Uint8List(patch.size);
  final input = await file.open();
  try {
    var count = 0;
    while (count < bytes.length) {
      final n = await input.readInto(bytes, count);
      _require(n > 0, 'Truncated AOT payload');
      count += n;
    }
    _require(await input.length() == count, 'Unexpected AOT payload length');
  } finally {
    await input.close();
  }
  _require(
    sha256.convert(bytes).toString() == patch.digest,
    'AOT payload changed',
  );
  return bytes;
});
