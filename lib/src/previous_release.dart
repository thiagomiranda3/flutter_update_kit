// Publisher-only lookup of a previous signed installer. No private key,
// installation, source reconstruction or release promotion is involved.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

import '../flutter_update_kit.dart';
import 'project_config.dart';
import 'project_doctor.dart';
import 'publication.dart';
import 'response_body.dart';

/// A checked installer for autoMapFrom, never an AOT source tree.
typedef PreviousInstaller = ({
  File file,
  bool cached,
  String version,
  String digest,
});

Future<FileSystemEntityType> _type(FileSystemEntity item) =>
    FileSystemEntity.type(item.path, followLinks: false);

/// Read a local published manifest, or opt into a direct public HTTPS
/// feed by providing a client. Null means no published installer exists.
Future<PreviousInstaller?> fetchPrevious(
  UpdateProject project,
  Directory cache, {
  File? manifest,
  http.Client? client,
}) async {
  if ((manifest == null) == (client == null)) {
    throw ArgumentError('Choose a local manifest or a direct static feed');
  }
  final config = project.runtime;
  final key = SimplePublicKey(
    base64Decode(config.publicKey),
    type: KeyPairType.ed25519,
  );
  final url = config.feed;
  late final Release release;
  if (manifest != null) {
    release = (await Publication.open(manifest, key)).release;
  } else {
    if (url == null) {
      throw ArgumentError(
        'Supply a downloaded GitHub manifest or configure a static feed',
      );
    }
    release = await Release.verify(
      utf8.decode(await readProjectResponse(client!, url)),
      key,
    );
  }
  final build = project.build;
  if (release.app != config.app ||
      release.target != config.target ||
      release.channel != config.channel ||
      release.abi != build['abi'] ||
      Version.parse(release.version) >= Version.parse(build['version']) ||
      (build['sequence'] != null && release.sequence >= build['sequence']) ||
      release.revoked.contains(release.version) ||
      (build['revoked'] as List?)?.contains(release.version) == true) {
    throw const FormatException(
      'Expected an older compatible release on the same channel',
    );
  }
  final asset = release.installer;
  if (asset == null) return null;
  final String? configured = build['installer'];
  final extension = p.extension(asset.name);
  final expected = switch (build['format']) {
    'inno' || 'nsis' => '.exe',
    'appimage' => '.AppImage',
    _ => configured == null ? null : p.extension(configured),
  };
  if (expected != null && extension != expected) {
    throw const FormatException(
      'Previous installer format differs from this project',
    );
  }
  if (await _type(cache) == FileSystemEntityType.notFound) {
    await cache.create(recursive: true);
  }
  if (await _type(cache) != FileSystemEntityType.directory) {
    throw const FormatException('Expected a private cache directory');
  }
  final file = File(p.join(cache.absolute.path, '${asset.digest}$extension'));
  Future<void> verify(File candidate) async {
    if (await _type(candidate) != FileSystemEntityType.file ||
        await candidate.length() != asset.size ||
        (await Artifact.fromFile(candidate)).digest != asset.digest) {
      throw const FormatException('Previous installer is missing or damaged');
    }
  }

  final cached = await _type(file) != FileSystemEntityType.notFound;
  if (!cached) {
    final work = await cache.createTemp('.previous-');
    try {
      final staged = File(p.join(work.path, 'installer$extension'));
      if (manifest != null) {
        final source = File(p.join(manifest.parent.path, asset.name));
        if (await _type(source) != FileSystemEntityType.file ||
            await source.length() != asset.size) {
          throw const FormatException('Missing or changed previous installer');
        }
        await source.copy(staged.path);
      } else {
        await _fetchAsset(
          client!,
          url!.resolve(asset.name),
          staged,
          asset.size,
        );
      }
      await verify(staged);
      if (await _type(file) == FileSystemEntityType.notFound) {
        await staged.rename(file.path);
      }
    } finally {
      await work.delete(recursive: true);
    }
  }
  await verify(file);
  return (
    file: file,
    cached: cached,
    version: release.version,
    digest: asset.digest,
  );
}

Future<void> _fetchAsset(
  http.Client client,
  Uri url,
  File output,
  int size,
) async {
  const idle = Duration(seconds: 30);
  final abort = Completer<void>();
  final request = http.AbortableRequest('GET', url, abortTrigger: abort.future)
    ..followRedirects = false
    ..headers['Accept-Encoding'] = 'identity';
  final sink = await output.open(mode: FileMode.write);
  final timer = Timer(const Duration(minutes: 15), () => abort.complete());
  try {
    final response = await client.send(request).timeout(idle);
    if (response.statusCode != 200 ||
        (response.contentLength ?? size) != size ||
        (response.headers['content-encoding'] ?? 'identity') != 'identity') {
      discardBody(response);
      throw const FormatException('Expected the complete previous installer');
    }
    var written = 0;
    await consumeBody(response.stream, url, abort, (bytes) async {
      written += bytes.length;
      if (written > size) {
        throw const FormatException('Oversized previous installer');
      }
      await sink.writeFrom(bytes);
    }, idleTimeout: idle);
    if (written != size) {
      throw const FormatException('Incomplete previous installer');
    }
    await sink.flush();
  } finally {
    timer.cancel();
    if (!abort.isCompleted) abort.complete();
    await sink.close();
  }
}
