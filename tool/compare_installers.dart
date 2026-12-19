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
  for (final cdc in [false, true]) {
    final root = await Directory.systemTemp.createTemp('installer-comparison-');
    try {
      for (final old in [true, false]) {
        final file = old ? previous : next;
        final release = Release(
          app: 'benchmark',
          channel: 'stable',
          target: target,
          version: old ? '1.0.0' : '2.0.0',
          sequence: old ? 1 : 2,
          installer: await Artifact.fromFile(
            file,
            differential: !old,
            fastCdc: !old && cdc,
          ),
        ).fitForPublication();
        final artifact = release.installer!;
        final envelope = utf8.encode(await release.sign(key));
        var requests = 0;
        var bytes = 0;
        final client = MockClient.streaming((request, _) async {
          if (request.url.path == '/feed.json') {
            return http.StreamedResponse(Stream.value(envelope), 200);
          }
          if (request.url.pathSegments.last != artifact.name) {
            throw StateError('Unexpected asset');
          }
          final range = request.headers['range'];
          int start = 0, end = artifact.size;
          if (range != null) {
            final pair = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
            start = int.parse(pair[1]!);
            end = int.parse(pair[2]!) + 1;
            if (start >= end || end > artifact.size) {
              throw StateError('Bad range');
            }
          }
          requests++;
          bytes += end - start;
          return http.StreamedResponse(
            file.openRead(start, end),
            range == null ? 200 : 206,
            contentLength: end - start,
            headers: {
              if (range != null)
                'content-range': 'bytes $start-${end - 1}/${artifact.size}',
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
                'algorithm': artifact.chunks.isNotEmpty
                    ? 'fastcdc'
                    : artifact.blocks.isNotEmpty
                    ? 'fixed'
                    : 'full',
                'fullBytes': artifact.size,
                'manifestBytes': envelope.length,
                'bodyBytes': bytes,
                'requests': requests,
                'reusedBytes': artifact.size - bytes,
              }),
            );
          }
        } finally {
          kit.dispose();
          client.close();
        }
      }
    } finally {
      await root.delete(recursive: true);
    }
  }
}
