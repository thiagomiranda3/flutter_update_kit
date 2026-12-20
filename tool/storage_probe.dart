// Compile this probe as a CLI. A child exits without closing its updater
// after persisting a partial file. No installer is executed by this probe.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void _require(bool value, String message) {
  if (!value) throw StateError(message);
}

const _prefix = 4096;
const _timeout = Duration(seconds: 30);

Future<UpdateKit> _kit(
  Directory root, {
  required bool owner,
  bool separateInstallation = false,
}) async {
  final key = await File(p.join(root.path, 'public')).readAsString();
  final wire = await File(p.join(root.path, 'feed')).readAsBytes();
  final bytes = await File(p.join(root.path, 'demo.exe')).readAsBytes();
  final client = MockClient.streaming((request, _) async {
    if (request.url.path == '/update.json') {
      return http.StreamedResponse(Stream.value(wire), 200);
    }
    final range = request.headers['Range'];
    await File(p.join(root.path, 'transfers')).writeAsString(
      '${range ?? "start"}\n',
      mode: FileMode.append,
      flush: true,
    );
    if (owner) {
      _require(range == null, 'Owner expected a fresh transfer');
      final stalled = StreamController<List<int>>();
      stalled.add(bytes.sublist(0, _prefix));
      return http.StreamedResponse(
        stalled.stream,
        200,
        headers: {'etag': '"fixture"'},
      );
    }
    _require(
      range == 'bytes=$_prefix-16383' &&
          request.headers['If-Range'] == '"fixture"',
      'Unexpected resumed range',
    );
    return http.StreamedResponse(
      Stream.value(bytes.sublist(_prefix)),
      206,
      headers: {
        'etag': '"fixture"',
        'content-range': 'bytes $_prefix-${bytes.length - 1}/${bytes.length}',
      },
    );
  });
  return UpdateKit(
    app: 'storage-probe',
    target: 'windows-x64',
    channel: 'stable',
    current: '1.0.0',
    abi: 'test',
    storage: Directory(
      p.join(root.path, separateInstallation ? 'other' : 'shared'),
    ),
    exclusiveStorage: true,
    sharedChunkStorage: separateInstallation
        ? Directory(p.join(root.path, 'shared'))
        : null,
    cacheBytes: 16384,
    publicKey: key,
    feed: Uri.https('fixture.invalid', '/update.json'),
    client: client,
    retries: 0,
    installerTrust: (_) async => false,
  );
}

Future<void> _owner(Directory root) async {
  final kit = await _kit(root, owner: true);
  final first = kit.events.firstWhere((e) => e.phase == Phase.downloading);
  final offer = (await kit.check())!;
  unawaited(kit.download(offer));
  _require(
    (await first.timeout(_timeout)).received == _prefix,
    'No partial file',
  );
  stdout.writeln('partial');
  await stdout.flush();
  await stdin.first.timeout(_timeout);
  // Deliberately skip every application cleanup callback.
  exit(17);
}

Future<void> _contended(Future<Object?> action) async {
  try {
    await action;
    throw StateError('Expected a busy storage owner');
  } on UpdateStorageBusy {
    return;
  }
}

Future<void> main(List<String> args) async {
  if (args.length == 2 && args.first == '--owner') {
    await _owner(Directory(args.last));
    return;
  }
  if (args.isNotEmpty ||
      !p.basename(Platform.resolvedExecutable).startsWith('storage_probe')) {
    throw ArgumentError(
      'Build tool/storage_probe.dart as a standalone CLI first',
    );
  }
  final root = await Directory.systemTemp.createTemp('kit storage probe ');
  try {
    final file = await File(p.join(root.path, 'demo.exe'))
        .writeAsBytes(List.generate(16384, (i) => i % 251));
    final key = await Ed25519().newKeyPair();
    final wire = await Release(
      app: 'storage-probe',
      target: 'windows-x64',
      channel: 'stable',
      version: '2.0.0',
      installer: await Artifact.fromFile(file, fastCdc: true),
    ).sign(key);
    await File(p.join(root.path, 'feed')).writeAsString(wire);
    await File(p.join(root.path, 'public'))
        .writeAsString(base64Encode((await key.extractPublicKey()).bytes));
    final child = await Process.start(Platform.resolvedExecutable, [
      '--owner',
      root.path,
    ]);
    final errors = child.stderr.transform(utf8.decoder).join();
    final kit = await _kit(root, owner: false);
    final other = await _kit(root, owner: false, separateInstallation: true);
    try {
      try {
        final line = await child.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first
            .timeout(_timeout);
        _require(line == 'partial', 'Child could not stage the prefix');
        await _contended(kit.check());
        await _contended(kit.clearDownloadCache(includeSharedChunks: true));
        await _contended(kit.pendingInstaller());
        // Independent policy and scratch space, same app and target cache.
        final independent = (await other.check())!;
        await other.clearDownloadCache();
        await _contended(other.clearDownloadCache(includeSharedChunks: true));
        await _contended(other.estimateDownload(independent));
        await _contended(other.download(independent));
        _require(
          await other.pendingInstaller() == null,
          'Unexpected installer',
        );
      } finally {
        child.stdin.writeln('exit');
        await child.stdin.close();
        _require(
          await child.exitCode.timeout(_timeout) == 17,
          'Child failed during transfer',
        );
        _require((await errors).isEmpty, 'Unexpected probe diagnostics');
      }
      var vetoes = 0;
      final updater = AutoUpdater(
        kit,
        autoDownload: false,
        prepareToQuit: () async {
          vetoes++;
          return false;
        },
        quit: () async => throw StateError('Unexpected handoff'),
      );
      final offer = (await updater.checkForUpdates())!;
      _require(updater.resumableBytes == _prefix, 'Missing persisted prefix');
      await updater.downloadUpdate();
      _require(
        !await updater.quitAndInstall(expected: offer.release),
        'Unexpected install',
      );
      _require(vetoes == 1, 'Expected the host exit veto');
      _require(
        (await kit.pendingInstaller())?.version == '2.0.0',
        'Staged release lost',
      );
      // A veto retains ownership of the first installation, but the shared
      // cache must be unlocked once the transfer completes.
      final second = (await other.check())!;
      _require(
        (await other.estimateDownload(second)).bytes == 0,
        'No cache hit',
      );
      await other.download(second, maxTransferBytes: 0);
      final removed = await other.clearDownloadCache(includeSharedChunks: true);
      _require(removed.chunkBytes == 16384, 'Shared cleanup skipped');
      _require(
        (await kit.downloadCacheUsage(includeSharedChunks: true)).chunkFiles ==
                0 &&
            (await kit.pendingInstaller())?.version == '2.0.0' &&
            (await other.pendingInstaller())?.version == '2.0.0',
        'Cleanup damaged a staged installer',
      );
      final log = await File(p.join(root.path, 'transfers')).readAsLines();
      _require(
        log.join(',') == 'start,bytes=$_prefix-16383',
        'Duplicate transfer',
      );
      stdout.writeln(
        'Contender blocked, owner exited mid-write, resumed 12288 bytes, '
        'retained the verified installer after a veto and reused all 16384 '
        'bytes in a second installation before shared cleanup',
      );
    } finally {
      await other.close();
      await kit.close();
    }
  } finally {
    await root.delete(recursive: true);
  }
}
