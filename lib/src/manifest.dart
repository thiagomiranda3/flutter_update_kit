// Sign the exact wire bytes. Parsing untrusted JSON never selects a key.
part of 'core.dart';

/// Delivery path selected for a verified offer.
enum UpdateKind {
  /// Stage a compatible resource or logic module.
  module,

  /// Stage a native desktop installer.
  installer,

  /// Delegate version selection to Sparkle.
  sparkle,
}

final _filename = releaseFilename;
final _digest = RegExp(r'^[a-f0-9]{64}$');
const _manifestLimit = Release.maxManifestBytes;
const _moduleLimit = 32 * 1024 * 1024;
const _installerLimit = 2 * 1024 * 1024 * 1024;
final _prefix = utf8.encode('flutter_update_kit/v1\x00');

void _require(bool valid, String reason) {
  if (!valid) throw FormatException(reason);
}

Version _version(String value) {
  final version = Version.parse(value);
  _require(
    version.build.isEmpty,
    'Use a release version without build metadata',
  );
  return version;
}

// Restrict shape checks to the wire boundary. Unknown names remain valid so
// older clients can still read releases that add optional capabilities.
extension _ManifestFields on Map<String, dynamic> {
  T field<T>(String name) {
    final value = this[name];
    if (value is T) return value;
    throw FormatException('Invalid manifest field: $name');
  }

  List<String> strings(String name) => [
    for (final value in field<List?>(name) ?? const [])
      if (value is String)
        value
      else
        throw FormatException('Invalid $name entry'),
  ];
}

/// Immutable file identity with an optional map for differential transfer.
class Artifact {
  /// Basename relative to the release manifest.
  final String name;

  /// Exact uncompressed file length in bytes.
  final int size;

  /// Lowercase SHA-256 of the complete file.
  final String digest;

  /// Aligned transfer block size in bytes.
  static const blockSize = 2 * 1024 * 1024;

  /// Ordered SHA-256 hashes for fixed-size blocks, or an empty list.
  final List<String> blocks;

  /// Variable-sized ranges in file order. Mutually exclusive with blocks.
  final List<ContentChunk> chunks;

  /// Validates the basename, size, hashes and complete block coverage.
  Artifact(
    this.name,
    this.size,
    this.digest, {
    List<String> blocks = const [],
    List<ContentChunk> chunks = const [],
  }) : blocks = List.unmodifiable(blocks),
       chunks = List.unmodifiable(chunks) {
    _require(
      chunks.isEmpty ||
          (blocks.isEmpty &&
              chunks.length <= (chunks.first.frameSize == null ? 1150 : 570) &&
              chunks.every(
                (c) =>
                    (c.frameSize == null) == (chunks.first.frameSize == null),
              ) &&
              chunks
                  .take(chunks.length - 1)
                  .every((c) => c.size >= ContentChunk.minimum) &&
              chunks.fold<int>(0, (sum, c) => sum + c.size) == size),
      'Invalid CDC map',
    );
    _require(
      blocks.isEmpty ||
          (blocks.length == (size + blockSize - 1) ~/ blockSize &&
              blocks.every(_digest.hasMatch)),
      'Invalid block map',
    );
    _require(
      _filename.hasMatch(name) &&
          _digest.hasMatch(digest) &&
          size > 0 &&
          size <= _installerLimit,
      'Invalid artifact',
    );
  }

  /// Hashes a local artifact and optionally generates its transfer map.
  static Future<Artifact> fromFile(
    File file, {
    bool differential = false,
    bool fastCdc = false,
    String? zstdPath,
  }) async {
    final initialSize = await file.length();
    _require(
      _filename.hasMatch(p.basename(file.path)) &&
          initialSize > 0 &&
          initialSize <= _installerLimit,
      'Invalid artifact',
    );
    final name = p.basename(file.path);
    final cdc = fastCdc || zstdPath != null;
    if (!differential && !cdc) {
      final hash = await sha256.bind(file.openRead()).first;
      _require(await file.length() == initialSize, 'Input changed');
      return Artifact(name, initialSize, hash.toString());
    }
    final path = file.path;
    final (:digest, :blocks, :chunks) = await Isolate.run(
      () => _mapFile(path, initialSize, cdc),
    );
    _require(await file.length() == initialSize, 'Input changed');
    if (zstdPath != null && chunks.isNotEmpty && chunks.length <= 570) {
      await _compressFrames(file, chunks, zstdPath);
    }
    return Artifact(name, initialSize, digest, blocks: blocks, chunks: chunks);
  }

  // Feed the whole-file hash from the same bytes as the transfer map. A
  // single range already contains the complete digest. Keep both hashes
  // off the UI isolate and consume each view before the buffer is reused.
  static Future<
    ({String digest, List<String> blocks, List<ContentChunk> chunks})
  >
  _mapFile(String path, int size, bool cdc) async {
    late String digest;
    late final hash = sha256.startChunkedConversion(
      ChunkedConversionSink<Digest>.withCallback(
        (values) => digest = values.single.toString(),
      ),
    );
    var seen = 0;
    void accept(Uint8List bytes) {
      seen += bytes.length;
      _require(seen <= size, 'Input changed');
      if (bytes.length != size) {
        hash.addSlice(bytes, 0, bytes.length, seen == size);
      }
    }

    final blocks = <String>[];
    final chunks = cdc
        ? await ContentChunk._scan(path, onChunk: accept)
        : <ContentChunk>[];
    if (chunks.length > 1150) return _mapFile(path, size, false);
    if (!cdc) {
      final input = File(path).openSync();
      try {
        while (seen < size) {
          final count = min(blockSize, size - seen);
          final bytes = input.readSync(count);
          _require(bytes.length == count, 'Input changed');
          accept(bytes);
          blocks.add(sha256.convert(bytes).toString());
        }
      } finally {
        input.closeSync();
      }
    }
    _require(seen == size, 'Input changed');
    if (blocks.length == 1) digest = blocks.single;
    if (chunks.length == 1) digest = chunks.single.digest;
    return (digest: digest, blocks: blocks, chunks: chunks);
  }

  Artifact._parse(Map<String, dynamic> map)
    : this(
        map.field<String>('name'),
        map.field<int>('size'),
        map.field<String>('sha256'),
        blocks: map.strings('blocks'),
        chunks: [
          for (final row in map.field<List?>('fastcdc1') ?? const [])
            switch (row) {
              [int size, String hash] => ContentChunk(size, hash),
              [int size, String hash, int compressed, String digest] =>
                ContentChunk(size, hash, compressed, digest),
              _ => throw const FormatException('Invalid FastCDC entry'),
            },
        ],
      );

  /// Serializes the file descriptor for a signed release.
  Map<String, Object> toJson() => {
    'name': name,
    'size': size,
    'sha256': digest,
    if (blocks.isNotEmpty) 'blocks': blocks,
    if (chunks.isNotEmpty) 'fastcdc1': chunks,
  };
}

/// A publisher consumes aggregate measurements from its own trusted monitor.
/// No client telemetry is collected. No data means no expansion.
class RolloutHealth {
  /// Release represented by the health sample.
  final String version;

  /// Observation and failure counts, minimum sample and tolerated failures in basis points.
  final int samples, failures, minimumSamples, maxFailureBasisPoints;

  /// Validates the sample and the publisher-defined failure budget.
  RolloutHealth({
    required this.version,
    required this.samples,
    required this.failures,
    required this.minimumSamples,
    required this.maxFailureBasisPoints,
  }) {
    _version(version);
    _require(
      samples >= 0 &&
          failures >= 0 &&
          failures <= samples &&
          minimumSamples > 0 &&
          maxFailureBasisPoints >= 0 &&
          maxFailureBasisPoints <= 10000,
      'Invalid health sample',
    );
  }

  /// Whether the sample is large enough and within the failure budget.
  bool get passes =>
      samples >= minimumSamples &&
      failures * 10000 <= samples * maxFailureBasisPoints;
}

/// Signed distribution policy and the artifacts for a single app, target and channel.
class Release {
  /// Maximum size of the signed JSON envelope accepted by the transport.
  static const maxManifestBytes = 128 * 1024;

  /// Application identity, release channel, build target, semantic version and notes.
  final String app, channel, target, version, notes;

  /// Percentage of eligible installations. Zero pauses deployment.
  final int rollout;

  /// Module compatibility contract and required bundled version.
  final String? abi, baseline;

  /// Whether the host should require this version immediately.
  final bool mandatory;

  /// Optional deadline after which this version is required.
  final DateTime? mandatoryAfter;

  /// Monotonic policy revision used to reject replays.
  final int sequence;

  /// Versions explicitly withdrawn by this policy.
  final Set<String> revoked;

  /// Evaluates the mandatory flag and deadline at the supplied instant.
  bool requiredAt(DateTime now) =>
      mandatory || (mandatoryAfter != null && !now.isBefore(mandatoryAfter!));

  /// Returns a newer policy that pauses deployment if the sample fails.
  Release withHealth(
    RolloutHealth health, {
    required int nextSequence,
    required int requestedRollout,
  }) {
    _require(
      sequence < nextSequence &&
          health.version == version &&
          requestedRollout >= 0 &&
          requestedRollout <= 100,
      'Wrong release or policy sequence',
    );
    final paused = !health.passes || requestedRollout == 0;
    return Release(
      app: app,
      channel: channel,
      target: target,
      version: version,
      notes: notes,
      abi: abi,
      baseline: baseline,
      module: module,
      installer: installer,
      aot: aot,
      sparkle: sparkle,
      sequence: nextSequence,
      rollout: paused ? 0 : requestedRollout,
      mandatory: !paused && mandatory,
      mandatoryAfter: paused ? null : mandatoryAfter,
      revoked: revoked,
    );
  }

  /// Adds versions to the permanent withdrawal list for this policy.
  /// Withdrawing the offered version stops rollout and clears deadlines.
  /// Existing withdrawals are retained even when only one version is added.
  Release withRevocations({
    required Set<String> versions,
    required int nextSequence,
  }) {
    _require(
      nextSequence > sequence && versions.difference(revoked).isNotEmpty,
      'Expected a newer sequence and at least one new withdrawal',
    );
    final blocked = {...revoked, ...versions};
    final paused = blocked.contains(version);
    return Release(
      app: app,
      channel: channel,
      target: target,
      version: version,
      notes: notes,
      abi: abi,
      baseline: baseline,
      module: module,
      installer: installer,
      aot: aot,
      sparkle: sparkle,
      sequence: nextSequence,
      rollout: paused ? 0 : rollout,
      mandatory: !paused && mandatory,
      mandatoryAfter: paused ? null : mandatoryAfter,
      revoked: blocked,
    );
  }

  /// Retains the artifacts while publishing to a different release channel.
  Release promote({
    required String toChannel,
    required String toVersion,
    required int nextSequence,
    int rollout = 100,
  }) => Release(
    app: app,
    channel: toChannel,
    target: target,
    version: toVersion,
    notes: notes,
    abi: abi,
    baseline: baseline,
    module: module,
    installer: installer,
    aot: version == toVersion ? aot : null,
    sparkle: sparkle,
    sequence: nextSequence,
    rollout: rollout,
    mandatory: mandatory,
    mandatoryAfter: mandatoryAfter,
    revoked: revoked,
  );

  /// Optional compatible payload and native installer fallback.
  final Artifact? module, installer;

  /// Optional signed code-only patch. Hosts without explicit opt-in use the
  /// installer or Sparkle as before. Requires a matching ABI and baseline.
  final Artifact? aot;

  /// Requests native Sparkle handoff on macOS.
  final bool sparkle;

  /// Creates a policy and rejects inconsistent rollout, platform and file combinations.
  Release({
    required this.app,
    required this.channel,
    required this.target,
    required this.version,
    this.notes = '',
    this.rollout = 100,
    this.abi,
    this.baseline,
    this.mandatory = false,
    this.sequence = 0,
    this.mandatoryAfter,
    Set<String> revoked = const {},
    this.module,
    this.installer,
    this.aot,
    this.sparkle = false,
  }) : revoked = Set.unmodifiable(revoked) {
    _require(
      sequence >= 0 && (revoked.isEmpty || sequence > 0),
      'Revocations need a signed sequence',
    );
    for (final version in revoked) {
      _version(version);
    }
    if (baseline != null) {
      _require(_version(baseline!) < _version(version), "Invalid baseline");
    }
    _require(
      (!mandatory && mandatoryAfter == null) || rollout == 100,
      "Mandatory updates require full rollout",
    );
    final parsed = _version(version);
    _require(
      app.isNotEmpty &&
          channel.isNotEmpty &&
          target.isNotEmpty &&
          rollout >= 0 &&
          rollout <= 100 &&
          (channel != 'stable' || !parsed.isPreRelease),
      'Invalid release',
    );
    _require(module != null || installer != null || sparkle, 'Empty release');
    if (aot case final patch?) {
      _require(
        module == null &&
            baseline != null &&
            abi != null &&
            abi!.isNotEmpty &&
            sequence > 0 &&
            patch.name.endsWith('.aot') &&
            patch.size <= 128 * 1024 * 1024 + (sparkle ? 256 : 4161) &&
            patch.blocks.isEmpty &&
            patch.chunks.isEmpty,
        'AOT requires a native fallback, versioned policy, ABI and baseline',
      );
    }
    if (module != null) {
      _require(
        module!.size <= _moduleLimit &&
            abi != null &&
            abi!.isNotEmpty &&
            (module!.name.endsWith('.evc') ||
                (baseline != null && module!.name.endsWith('.overlay'))),
        'Invalid module',
      );
    }
    if (installer != null) {
      _require(
        (target.startsWith('windows-') &&
                ['.exe', '.msix'].contains(p.extension(installer!.name))) ||
            (target.startsWith('linux-') &&
                [
                  '.AppImage',
                  '.deb',
                  '.rpm',
                ].contains(p.extension(installer!.name))),
        'Unsupported installer',
      );
    }
    _require(!sparkle || target.startsWith('macos-'), 'Sparkle requires macOS');
  }

  // Storage IDs deliberately survive policy revisions. Consent and
  // activation instead compare every recognized signed release field.
  bool _sameRelease(Release other) => _payload() == other._payload();

  String _payload() => jsonEncode({
    'app': app,
    'channel': channel,
    'target': target,
    'version': version,
    'notes': notes,
    'rollout': rollout,
    'abi': abi,
    'baseline': baseline,
    'mandatory': mandatory,
    'sequence': sequence,
    'mandatoryAfter': mandatoryAfter?.toUtc().toIso8601String(),
    'revoked': revoked.toList()..sort(),
    'module': module,
    'installer': installer,
    if (aot != null) 'aot': aot,
    'sparkle': sparkle,
  });

  /// Exact byte size of the JSON envelope emitted by [sign], including
  /// base64 padding and the 64-byte Ed25519 signature. Excludes a newline.
  int get signedManifestBytes {
    final size = utf8.encode(_payload()).length;
    const overhead = '{"data":"","signature":""}'.length + 88;
    return overhead + 4 * ((size + 2) ~/ 3);
  }

  /// Keeps the original release if it fits. Otherwise remove only optional
  /// installer range metadata and retain the full file, digest and policy.
  /// Throws if even the compact release exceeds [maxManifestBytes].
  Release fitForPublication() {
    if (signedManifestBytes <= maxManifestBytes) return this;
    final asset = installer;
    if (asset == null || (asset.blocks.isEmpty && asset.chunks.isEmpty)) {
      throw const FormatException('Manifest too large');
    }
    final compact = Release(
      app: app,
      channel: channel,
      target: target,
      version: version,
      notes: notes,
      rollout: rollout,
      abi: abi,
      baseline: baseline,
      mandatory: mandatory,
      sequence: sequence,
      mandatoryAfter: mandatoryAfter,
      revoked: revoked,
      module: module,
      installer: Artifact(asset.name, asset.size, asset.digest),
      aot: aot,
      sparkle: sparkle,
    );
    _require(
      compact.signedManifestBytes <= maxManifestBytes,
      'Manifest too large',
    );
    return compact;
  }

  /// Signs an envelope with the publisher's private Ed25519 key.
  Future<String> sign(KeyPair key) async {
    final payload = utf8.encode(_payload());
    final signature = await Ed25519().sign([
      ..._prefix,
      ...payload,
    ], keyPair: key);
    final envelope = jsonEncode({
      'data': base64Encode(payload),
      'signature': base64Encode(signature.bytes),
    });
    _require(envelope.length <= _manifestLimit, 'Manifest too large');
    return envelope;
  }

  /// Checks the exact signed payload before decoding its fields.
  static Future<Release> verify(String envelope, SimplePublicKey key) async {
    _require(envelope.length <= _manifestLimit, 'Manifest too large');
    late List<int> bytes, signature;
    try {
      final outer = jsonDecode(envelope);
      if (outer is! Map<String, dynamic>) {
        throw const FormatException();
      }
      bytes = base64Decode(outer.field<String>('data'));
      signature = base64Decode(outer.field<String>('signature'));
    } on FormatException {
      // The original exception can include a snippet of the HTTP response.
      throw const FormatException('Invalid manifest envelope');
    }
    _require(
      signature.length == 64 &&
          await Ed25519().verify([
            ..._prefix,
            ...bytes,
          ], signature: Signature(signature, publicKey: key)),
      'Invalid manifest signature',
    );
    final fields = jsonDecode(utf8.decode(bytes));
    if (fields is! Map<String, dynamic>) {
      throw const FormatException('Expected manifest fields');
    }
    // No mandatory extensions are defined for v1. Older releases ignored
    // this name. Never publish an incompatible policy on a legacy endpoint.
    if (fields.containsKey('requiredFeatures')) {
      _require(
        fields.field<List>('requiredFeatures').isEmpty,
        'Unsupported required feed feature',
      );
    }
    Artifact? read(String key) {
      final map = fields.field<Map<String, dynamic>?>(key);
      return map == null ? null : Artifact._parse(map);
    }

    final deadline = fields.field<String?>('mandatoryAfter');
    return Release(
      app: fields.field<String>('app'),
      channel: fields.field<String>('channel'),
      target: fields.field<String>('target'),
      version: fields.field<String>('version'),
      notes: fields.field<String>('notes'),
      rollout: fields.field<int>('rollout'),
      abi: fields.field<String?>('abi'),
      baseline: fields.field<String?>('baseline'),
      mandatory: fields.field<bool?>('mandatory') ?? false,
      sequence: fields.field<int?>('sequence') ?? 0,
      mandatoryAfter: deadline == null ? null : DateTime.parse(deadline),
      revoked: fields.strings('revoked').toSet(),
      module: read('module'),
      installer: read('installer'),
      aot: read('aot'),
      sparkle: fields.field<bool>('sparkle'),
    );
  }
}

/// A verified offer returned by a check on the originating kit.
class Update {
  /// Authenticated release metadata including notes and rollout policy.
  final Release release;

  /// Selected delivery mechanism.
  final UpdateKind kind;

  /// True only on the ready event after successful code-only staging.
  /// [kind] and [artifact] still describe the original native fallback.
  final bool stagedAot;

  /// A check found the exact signed installer already staged and intact.
  /// This is a snapshot. Installation revalidates the file and policy.
  final bool installerReady;
  final String _envelope;
  final Uri _directory;
  final Map<String, Uri> _assets;
  Update._(
    this.release,
    this.kind,
    this._envelope,
    this._directory,
    this._assets, {
    this.stagedAot = false,
    this.installerReady = false,
  });

  /// Selected file, or null for a Sparkle handoff.
  Artifact? get artifact =>
      kind == UpdateKind.module ? release.module : release.installer;
}
