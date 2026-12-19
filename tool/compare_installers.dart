// Compare two local desktop packages using an isolated client per algorithm.
// No installer runs. The simulated server reads exactly the requested ranges.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  String? executable;
  if (args.length == 4 && args[0] == '--zstd') {
    executable = args[1];
    if (!p.isAbsolute(executable) || !await File(executable).exists()) {
      throw ArgumentError('Choose an absolute path to a local zstd executable');
    }
    args = args.skip(2).toList();
  }
  if (args.length != 2 || p.extension(args.first) != p.extension(args.last)) {
    throw ArgumentError('Expected two installers with the same extension');
  }
  final target = switch (p.extension(args.last)) {
    '.exe' || '.msix' => 'windows-x64',
    '.deb' || '.rpm' || '.AppImage' => 'linux-x64',
    _ => throw ArgumentError('Expected .exe, .msix, .deb, .rpm or .AppImage'),
  };
  final previous = File(args.first);
  final next = File(args.last);
  final key = await Ed25519().newKeyPair();
  final public = base64Encode((await key.extractPublicKey()).bytes);
  for (final mode in [
    'fixed',
    'fastcdc',
    if (executable != null) ...['zstd', 'cold'],
  ]) {
    final compressed = mode == 'zstd' || mode == 'cold';
    final root = await Directory.systemTemp.createTemp('installer-comparison-');
    try {
      for (final old in [if (mode != 'cold') true, false]) {
        // Generate sidecars only in private storage, even if the release
        // directory already contains a file with the same name.
        final encoder = compressed && !old ? executable : null;
        final file = old
            ? previous
            : encoder == null
            ? next
            : await next.copy(
                p.join(
                  (await root.createTemp('assets-')).path,
                  p.basename(next.path),
                ),
              );
        final release = Release(
          app: 'benchmark',
          channel: 'stable',
          target: target,
          version: old ? '1.0.0' : '2.0.0',
          sequence: old ? 1 : 2,
          installer: await Artifact.fromFile(
            file,
            differential: !old,
            fastCdc: !old && mode != 'fixed',
            zstdPath: encoder,
          ),
        ).fitForPublication();
        final artifact = release.installer!;
        final sidecar = File('${file.path}.zst');
        if (encoder != null) {
          if (!artifact.hasZstd) {
            throw StateError('The compressed map does not fit');
          }
          await artifact.verifySidecar(sidecar);
        }
        final envelope = utf8.encode(await release.sign(key));
        var requests = 0;
        var bytes = 0;
        var frameBytes = 0;
        final client = MockClient.streaming((request, _) async {
          if (request.url.path == '/feed.json') {
            return http.StreamedResponse(Stream.value(envelope), 200);
          }
          final frames =
              encoder != null && request.url.path == '/${artifact.name}.zst';
          final source = frames ? sidecar : file;
          final length = frames ? await source.length() : artifact.size;
          if (!frames && request.url.pathSegments.last != artifact.name) {
            throw StateError('Unexpected asset');
          }
          final range = request.headers['range'];
          int start = 0, end = length;
          if (range != null) {
            final pair = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
            start = int.parse(pair[1]!);
            end = int.parse(pair[2]!) + 1;
            if (start >= end || end > length) {
              throw StateError('Bad range');
            }
          }
          requests++;
          bytes += end - start;
          if (frames) frameBytes += end - start;
          return http.StreamedResponse(
            source.openRead(start, end),
            range == null ? 200 : 206,
            contentLength: end - start,
            headers: {
              if (range != null)
                'content-range': 'bytes $start-${end - 1}/$length',
            },
          );
        });
        final kit = UpdateKit(
          app: release.app,
          target: target,
          channel: release.channel,
          abi: 'installer-only',
          current: old ? '0.9.0' : '1.0.0',
          feed: Uri.https('updates.invalid', '/feed.json'),
          storage: root,
          publicKey: public,
          client: client,
          reusePreviousInstaller: true,
          zstdPath: encoder,
          recheckInstallers: true,
          retries: 0,
        );
        try {
          final offer = (await kit.check())!;
          final plan = await kit.estimateDownload(offer);
          if (requests != 0) throw StateError('Preview requested a payload');
          await kit.download(offer);
          if (plan.bytes != bytes ||
              plan.requests != requests ||
              kit.lastEvent?.transferred != bytes ||
              (await kit.pendingInstaller())?.installer?.digest !=
                  artifact.digest) {
            throw StateError(
              'Estimate or verified installer differs from transfer',
            );
          }
          if (!old) {
            stdout.writeln(
              jsonEncode({
                'file': artifact.name,
                'algorithm': artifact.hasZstd
                    ? 'fastcdc-zstd'
                    : artifact.chunks.isNotEmpty
                    ? 'fastcdc'
                    : artifact.blocks.isNotEmpty
                    ? 'fixed'
                    : 'full',
                'fullBytes': artifact.size,
                'manifestBytes': envelope.length,
                'bodyBytes': bytes,
                'requests': requests,
                if (encoder == null)
                  'reusedBytes': artifact.size - bytes
                else ...{
                  'previousInstaller': mode != 'cold',
                  'frameBytes': frameBytes,
                  'sidecarBytes': await sidecar.length(),
                  'savedBytes': artifact.size - bytes,
                },
              }),
            );
          }
        } finally {
          await kit.close();
          client.close();
        }
      }
    } finally {
      await root.delete(recursive: true);
    }
  }
}
