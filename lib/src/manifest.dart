// Sign the exact wire bytes. Parsing untrusted JSON never selects a key.
part of '../flutter_update_kit.dart';

enum UpdateKind { module, installer, sparkle }

final _filename = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]{0,179}$');
final _digest = RegExp(r'^[a-f0-9]{64}$');
const _manifestLimit = 128 * 1024;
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

class Artifact {
  final String name;
  final int size;
  final String digest;

  static const blockSize = 2 * 1024 * 1024;
  final List<String> blocks;
  final List<ContentChunk> chunks;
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

  static Future<Artifact> fromFile(
    File file, {
    bool differential = false,
    bool fastCdc = false,
    String? zstdPath,
  }) async {
    final blocks = <String>[];
    final chunks = (fastCdc || zstdPath != null)
        ? await ContentChunk.scan(file)
        : <ContentChunk>[];
    if (chunks.length > 1150) chunks.clear();
    if (zstdPath != null && chunks.isNotEmpty && chunks.length <= 570) {
      await _compressFrames(file, chunks, zstdPath);
    }
    if ((differential || fastCdc || zstdPath != null) && chunks.isEmpty) {
      final input = await file.open();
      try {
        while (true) {
          final bytes = await input.read(blockSize);
          if (bytes.isEmpty) break;
          blocks.add(sha256.convert(bytes).toString());
        }
      } finally {
        await input.close();
      }
    }
    return Artifact(
      p.basename(file.path),
      await file.length(),
      (await sha256.bind(file.openRead()).first).toString(),
      blocks: blocks,
      chunks: chunks,
    );
  }

  Artifact._parse(Map<String, dynamic> map)
    : this(
        map['name'],
        map['size'],
        map['sha256'],
        blocks: List<String>.from(map['blocks'] ?? const []),
        chunks: [
          for (final row in (map['fastcdc1'] ?? const []) as List)
            row.length == 2
                ? ContentChunk(row[0], row[1])
                : ContentChunk(row[0], row[1], row[2], row[3]),
        ],
      );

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
  final String version;
  final int samples, failures, minimumSamples, maxFailureBasisPoints;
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
  bool get passes =>
      samples >= minimumSamples &&
      failures * 10000 <= samples * maxFailureBasisPoints;
}

class Release {
  final String app, channel, target, version, notes;
  final int rollout;
  final String? abi, baseline;
  final bool mandatory;
  final DateTime? mandatoryAfter;
  final int sequence;
  final Set<String> revoked;

  bool requiredAt(DateTime now) =>
      mandatory || (mandatoryAfter != null && !now.isBefore(mandatoryAfter!));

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
      sparkle: sparkle,
      sequence: nextSequence,
      rollout: paused ? 0 : requestedRollout,
      mandatory: !paused && mandatory,
      mandatoryAfter: paused ? null : mandatoryAfter,
      revoked: revoked,
    );
  }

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
    sparkle: sparkle,
    sequence: nextSequence,
    rollout: rollout,
    mandatory: mandatory,
    mandatoryAfter: mandatoryAfter,
    revoked: revoked,
  );
  final Artifact? module, installer;
  final bool sparkle;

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

  Future<String> sign(KeyPair key) async {
    final payload = utf8.encode(
      jsonEncode({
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
        'sparkle': sparkle,
      }),
    );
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

  static Future<Release> verify(String envelope, SimplePublicKey key) async {
    _require(envelope.length <= _manifestLimit, 'Manifest too large');
    final outer = jsonDecode(envelope) as Map<String, dynamic>;
    final bytes = base64Decode(outer['data']);
    final signature = base64Decode(outer['signature']);
    _require(
      signature.length == 64 &&
          await Ed25519().verify([
            ..._prefix,
            ...bytes,
          ], signature: Signature(signature, publicKey: key)),
      'Invalid manifest signature',
    );
    final fields = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    Artifact? read(String key) =>
        fields[key] == null ? null : Artifact._parse(fields[key]);
    return Release(
      app: fields['app'],
      channel: fields['channel'],
      target: fields['target'],
      version: fields['version'],
      notes: fields['notes'],
      rollout: fields['rollout'],
      abi: fields['abi'],
      baseline: fields['baseline'],
      mandatory: fields['mandatory'] ?? false,
      sequence: fields['sequence'] ?? 0,
      mandatoryAfter: fields['mandatoryAfter'] == null
          ? null
          : DateTime.parse(fields['mandatoryAfter']),
      revoked: Set<String>.from(fields['revoked'] ?? const []),
      module: read('module'),
      installer: read('installer'),
      sparkle: fields['sparkle'],
    );
  }
}

class Update {
  final Release release;
  final UpdateKind kind;
  final String _envelope;
  final Uri _directory;
  final Map<String, Uri> _assets;
  Update._(
    this.release,
    this.kind,
    this._envelope,
    this._directory,
    this._assets,
  );
  Artifact? get artifact =>
      kind == UpdateKind.module ? release.module : release.installer;
}
