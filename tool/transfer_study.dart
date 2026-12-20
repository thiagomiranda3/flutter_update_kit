// Publisher experiment. Never run these inert packages as applications.
// All signed exports, client state and TLS credentials live in one-off roots.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/aot_plan.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/pack.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:path/path.dart' as p;

import 'compare_trees.dart';
import 'https_fixture.dart';

typedef Row = Map<String, Object>;

const _app = 'transfer.study', _target = 'linux-x64', _channel = 'stable';

enum Strategy { auto, size, speed, disabled }

String _version(int revision) => '$revision.0.0';

Future<Uint8List> _fixture(Object? input, int size, int seed) async {
  if (input != null) {
    final file = File(input as String);
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() > 64 * 1024 * 1024 ||
        await file.length() == 0) {
      throw const FormatException('Use a regular fixture of 1 byte to 64 MiB');
    }
    return file.readAsBytes();
  }
  final random = Random(seed);
  return Uint8List(size)
    ..setAll(0, Iterable.generate(size, (_) => random.nextInt(256)));
}

Future<Row> _inventory(
  Directory dir,
  Release release,
  SimpleKeyPair signer,
) async {
  final manifest = await File(p.join(dir.path, 'update.json'))
      .writeAsString(await release.sign(signer));
  final export = await Publication.open(
    manifest,
    await signer.extractPublicKey(),
  );
  return {
    for (final file in await export.verifyFiles())
      p.basename(file): await File(file).length(),
  };
}

Future<Row> _module(Directory root, SimpleKeyPair signer) async {
  final old = await root.createTemp(), next = await root.createTemp();
  for (final dir in [old, next]) {
    await File(p.join(dir.path, 'rule.dart'))
        .writeAsString('int main(int x) => x + ${dir == old ? 1 : 2};');
  }
  final decision = await plan(old, next, entry: 'rule.dart');
  final module = (await pack(decision, next, await root.createTemp()))!;
  final release = Release(
    app: _app,
    target: _target,
    channel: _channel,
    version: _version(2),
    baseline: _version(1),
    abi: 'logic-v1',
    module: await Artifact.fromFile(module),
  );
  return {
    'sourcePlan': decision.reason,
    'build': decision.delivery.name,
    'upload': await _inventory(module.parent, release, signer),
    'action':
        'Trial on a compatible host. Keep the confirmed module on failure.',
  };
}

// Prices and population apply to a single publication of revision three.
// All clients share one map. Select by forecast, not by the observed outcome.
Row forecast(List<Row> rows, Map<String, dynamic> options) {
  final mode = Strategy.values.byName(options['mode'] ?? 'auto');
  int count(String key, int fallback) {
    final value = options[key] ?? fallback;
    if (value is! int || value < 0 || value > 1000000000) {
      throw FormatException(key);
    }
    return value;
  }

  double price(String key) {
    final value = options[key] ?? 0;
    if (value is! num || !value.isFinite || value < 0 || value > 1e9) {
      throw FormatException(key);
    }
    return value.toDouble();
  }

  final users = {1: count('v1', 250), 2: count('v2', 750)};
  final throughput = count('bytesPerSecond', 4 * 1024 * 1024);
  final latency = count('latencyMs', 40);
  if (throughput == 0 || latency > 5000) {
    throw const FormatException('Invalid link');
  }
  final costs = <Row>[];
  for (final method in ['full', 'fixed', 'fastcdc']) {
    int payload = 0, gets = 0, metadata = 0, upload = 0;
    for (final entry in users.entries) {
      final row = rows.singleWhere(
        (r) => r['from'] == entry.key && r['to'] == 3 && r['case'] == method,
      );
      payload += (row['predictedBytes'] as int) * entry.value;
      gets += ((row['predictedRequests'] as int) + 2) * entry.value;
      metadata += 2 * (row['manifestBytes'] as int) * entry.value;
      upload = (row['manifestBytes'] as int) + (row['assembledBytes'] as int);
    }
    final bytes = payload + metadata;
    final score = switch (mode) {
      Strategy.disabled => method == 'full' ? 0 : 1,
      Strategy.size => bytes,
      Strategy.speed => bytes / throughput + gets * latency / 1000,
      Strategy.auto => bytes + gets * transferRequestCost,
    };
    costs.add({
      'method': method,
      'score': score,
      'payloadBytes': payload,
      'metadataBytes': metadata,
      'requests': gets,
      'uploadBytes': upload,
      'estimatedCost':
          bytes / (1 << 30) * price('egressPerGiB') +
          upload / (1 << 30) * price('storagePerGiB') +
          gets / 1000 * price('per1000Requests'),
    });
  }
  return {
    'mode': mode.name,
    'v1': users[1]!,
    'v2': users[2]!,
    'selected': costs.reduce(
      (a, b) => (a['score'] as num) <= (b['score'] as num) ? a : b,
    )['method']!,
    'candidates': costs,
  };
}

// Only use local ZIPs created by getman_archives.py. The digest of every
// staged copy has already been matched to the trusted, signed input.
Future<void> _verifyMacArchive(File archive, Directory root, int number) async {
  final dir = await root.createTemp('verify-');
  try {
    final bundle = p.join(dir.path, 'getman.app');
    final extracted = await Process.run('/usr/bin/ditto', [
      '-x',
      '-k',
      archive.path,
      dir.path,
    ]);
    if (extracted.exitCode != 0) throw StateError('Cannot read local archive');
    final signature = await Process.run('/usr/bin/codesign', [
      '--verify',
      '--deep',
      '--strict',
      bundle,
    ]);
    final version = await Process.run('/usr/bin/plutil', [
      '-extract',
      'CFBundleShortVersionString',
      'raw',
      '-o',
      '-',
      p.join(bundle, 'Contents', 'Info.plist'),
    ]);
    if (signature.exitCode != 0 ||
        version.exitCode != 0 ||
        version.stdout.toString().trim() != _version(number)) {
      throw StateError('Failed recovered app signature or version check');
    }
  } finally {
    await dir.delete(recursive: true);
  }
}

Future<Row> study(Map<String, dynamic> options) async {
  const keys = {
    'mode',
    'reference',
    'nativeV1',
    'nativeV3',
    'trustedMacArchives',
    'v1',
    'v2',
    'latencyMs',
    'bytesPerSecond',
    'egressPerGiB',
    'storagePerGiB',
    'per1000Requests',
  };
  final latency = options['latencyMs'] ?? 40;
  final archives = options['trustedMacArchives'];
  if (archives != null &&
      (!Platform.isMacOS ||
          archives is! String ||
          archives.isEmpty ||
          options['reference'] != null ||
          options['nativeV1'] != null)) {
    throw const FormatException('Use a separate local macOS archive set');
  }
  if (options.keys.any((key) => !keys.contains(key)) ||
      latency is! int ||
      latency < 0 ||
      latency > 5000 ||
      (options['nativeV1'] == null) != (options['nativeV3'] == null)) {
    throw const FormatException('Invalid study options');
  }
  final root = await Directory.systemTemp.createTemp('transfer-study-');
  try {
    final site = await root.createTemp('site-');
    var scenario = '', rejected = 0, metadata = 0;
    final server = await HttpsFixture.start(
      site,
      beforeResponse: (request) async {
        if (scenario == 'slow') {
          await Future<void>.delayed(Duration(milliseconds: latency));
        }
        if (request.uri.path == '/update.json') {
          metadata++;
        } else if (scenario == 'no-ranges' &&
            request.headers['range'] != null) {
          rejected++;
          return 416;
        } else if (scenario == 'retry' && rejected == 0) {
          rejected++;
          return 503;
        }
        return null;
      },
    );
    final client = server.client();
    try {
      final signer = await Ed25519().newKeyPair();
      final runner = await Ed25519().newKeyPair();
      final public = base64Encode((await signer.extractPublicKey()).bytes);
      final trees = <int, Directory>{};
      final installers = <int, File>{};
      final assets = <(int, String), Artifact>{};
      for (final n in [1, 2, 3]) {
        installers[n] = File(p.join(site.path, 'fixture-$n.AppImage'));
      }
      if (archives == null) {
        final reference = await _fixture(options['reference'], 6 << 20, 17);
        final first = await _fixture(options['nativeV1'], 400000, 29);
        final last = await _fixture(options['nativeV3'], 400000, 31);
        final image = await _fixture(null, 1 << 20, 88);
        for (final n in [1, 2, 3]) {
          final dir = trees[n] = await root.createTemp('tree-');
          final lib = await Directory(p.join(dir.path, 'lib')).create();
          final native = n == 3 ? last : first;
          image[64] = n;
          await File(p.join(dir.path, 'runner')).writeAsString('fixture');
          await File(p.join(dir.path, 'common.bin')).writeAsBytes(reference);
          await File(p.join(lib.path, 'libapp.so')).writeAsBytes(image);
          await File(p.join(lib.path, 'native.so')).writeAsBytes(native);
          final file = installers[n]!;
          final output = file.openWrite();
          output
            ..add(image)
            ..add(reference)
            ..add(native);
          await output.close();
        }
      } else {
        for (final n in [1, 2, 3]) {
          final file = installers[n]!;
          final input = File(p.join(archives as String, '$n.zip'));
          if (await FileSystemEntity.type(input.path, followLinks: false) !=
                  FileSystemEntityType.file ||
              await input.length() > 128 << 20) {
            throw const FormatException('Expected a regular ZIP up to 128 MiB');
          }
          await input.copy(file.path);
          await _verifyMacArchive(file, root, n);
        }
      }
      for (final n in [1, 2, 3]) {
        final file = installers[n]!;
        for (final method in ['fastcdc', 'fixed', 'full']) {
          assets[(n, method)] = await Artifact.fromFile(
            file,
            fastCdc: method == 'fastcdc',
            differential: method == 'fixed',
          );
        }
      }
      final rows = <Row>[], plans = <Row>[];
      final intermediate = File(p.join(root.path, 'intermediate.AppImage'));
      Future<Row> run(
        int from,
        int to,
        String test, {
        File? seed,
        Directory? cache,
      }) async {
        final method = switch (test) {
          'fixed' || 'full' => test,
          _ => 'fastcdc',
        };
        final artifact = assets[(to, method)]!;
        final release = Release(
          app: _app,
          channel: _channel,
          target: _target,
          version: _version(to),
          sequence: to,
          installer: artifact,
        );
        final files = await _inventory(site, release, signer);
        final manifest = files['update.json'] as int;
        final storage = await root.createTemp('session-');
        final kit = UpdateKit(
          app: _app,
          channel: _channel,
          target: _target,
          current: _version(from),
          abi: 'installer',
          publicKey: public,
          feed: server.feed,
          client: client,
          storage: storage,
          retries: 1,
          parallelism: 1,
          recheckInstallers: true,
          exclusiveStorage: true,
          sharedChunkStorage: cache,
          cacheBytes: cache == null ? 0 : 160 << 20,
        );
        final bytes = server.bytesServed, calls = server.requests;
        scenario = test;
        metadata = rejected = 0;
        final clock = Stopwatch()..start();
        try {
          final update = (await kit.check())!;
          final estimate = await kit.estimateDownload(update, reuseFrom: seed);
          final previewMs = clock.elapsedMilliseconds;
          if (test == 'lost-intermediate') await intermediate.delete();
          await kit.download(update, reuseFrom: seed);
          final accepted = kit.lastEvent!.transferred;
          if ((await kit.pendingInstaller())?.installer?.digest !=
              artifact.digest) {
            throw StateError('Wrong reconstructed installer');
          }
          final consumed = server.bytesServed - bytes - metadata * manifest;
          final requests = server.requests - calls - metadata;
          final measuredMs = clock.elapsedMilliseconds;
          if (test == 'first-hop' || archives != null) {
            final staged = await storage
                .list(recursive: true)
                .where((item) => item.path.endsWith('.AppImage'))
                .single;
            if (archives != null) {
              await _verifyMacArchive(File(staged.path), root, to);
            }
            if (test == 'first-hop') {
              await File(staged.path).copy(intermediate.path);
            }
          }
          final fallback = test == 'lost-intermediate' || test == 'no-ranges';
          if (metadata != 2 ||
              accepted != consumed ||
              (fallback && consumed != artifact.size) ||
              (test == 'retry' && rejected != 1) ||
              (!fallback &&
                  rejected == 0 &&
                  (consumed != estimate.bytes ||
                      requests != estimate.requests))) {
            throw StateError('Unexpected traffic for $test');
          }
          return {
            'from': from,
            'to': to,
            'case': test,
            'map': method,
            'manifestBytes': manifest,
            'upload': files,
            'predictedBytes': estimate.bytes,
            'predictedRequests': estimate.requests,
            'bodyBytes': consumed,
            'requests': requests,
            'rejected': rejected,
            'assembledBytes': artifact.size,
            'reusedBytes': artifact.size - consumed,
            'checkAndEstimateMs': previewMs,
            'totalMs': measuredMs,
            if (archives != null) 'verifiedMacArchive': true,
          };
        } finally {
          await kit.close();
          await storage.delete(recursive: true);
        }
      }

      for (final (a, b) in [(1, 2), (2, 3), (1, 3)]) {
        if (archives == null) {
          final before = trees[a]!, after = trees[b]!;
          final decision = await plan(before, after);
          final patch = await planAot(
            target: _target,
            installed: before,
            updated: after,
            app: _app,
            current: _version(a),
            version: _version(b),
            sequence: b,
            signer: runner,
            entry: 'runner',
          );
          if ((patch.patch != null) != (b == 2)) {
            throw StateError('Wrong native boundary');
          }
          Row? upload;
          if (patch.patch case final data?) {
            final code = await File(p.join(site.path, 'candidate.aot'))
                .writeAsBytes(data);
            final release = Release(
              app: _app,
              channel: _channel,
              target: _target,
              version: _version(b),
              sequence: b,
              baseline: _version(a),
              abi: 'runner',
              installer: assets[(b, 'fastcdc')],
              aot: await Artifact.fromFile(code),
            );
            upload = await _inventory(site, release, signer);
          }
          plans.add({
            'from': a,
            'to': b,
            'sourcePlan': decision.reason,
            'changes': decision.changes,
            'codePlan': patch.reason,
            'optInUpload': ?upload,
            'action': b == 2
                ? 'Optional signed code trial and restart, retain native fallback'
                : 'Approve full native package and restart. Reject code-only delivery.',
            'tree': await compareTrees(before, after),
          });
        }
        for (final test in [
          'full',
          'fixed',
          'fastcdc',
          'slow',
          'retry',
          'no-ranges',
          'cold',
        ]) {
          rows.add(
            await run(a, b, test, seed: test == 'cold' ? null : installers[a]),
          );
        }
        final cache = await root.createTemp('cache-');
        await run(0, a, 'prime', cache: cache);
        rows.add(await run(a, b, 'warm', cache: cache));
        await cache.delete(recursive: true);
      }
      // Exactly two hops. The first result is verified before copying. It
      // never becomes the running version. Lose that copy after preview.
      final firstHop = await run(1, 2, 'first-hop', seed: installers[1]);
      final finalHop = await run(1, 3, 'second-hop', seed: intermediate);
      final fallback = await run(1, 3, 'lost-intermediate', seed: intermediate);
      return {
        'app': _app,
        'target': _target,
        'fixture': archives != null
            ? 'trusted macOS ZIPs in a transport-only fixture'
            : options['reference'] == null
            ? 'synthetic'
            : 'local reference',
        if (archives == null)
          'native': options['nativeV1'] == null ? 'synthetic' : 'local pair',
        'latencyMs': latency,
        if (archives == null) 'module': await _module(root, signer),
        'plans': plans,
        'transfers': rows,
        'chain': [firstHop, finalHop],
        'interruptedFinalHop': fallback,
        'forecast': forecast(rows, options),
        'peakRss': ProcessInfo.maxRss,
      };
    } finally {
      client.close();
      await server.close();
    }
  } finally {
    await root.delete(recursive: true);
  }
}

Future<void> main(List<String> args) async {
  if (args.length > 1) throw ArgumentError('transfer_study [options.json]');
  final result = await study(
    args.isEmpty ? {} : jsonDecode(await File(args.single).readAsString()),
  );
  stdout.writeln(const JsonEncoder.withIndent('  ').convert(result));
}
