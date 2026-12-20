// Offline release checks. Network access requires an explicit probe of the
// configured static feed. Diagnostics never include response or input text.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../flutter_update_kit.dart';
import '../preflight.dart';
import 'desktop_config.dart';
import 'project_config.dart';
import 'response_body.dart';

/// Stable, JSON-safe checks for local release automation.
final class ProjectReport {
  final _checks = <Map<String, String>>[];

  /// Any failed requirement blocks a release.
  bool get failed => _checks.any((item) => item['severity'] == 'error');

  /// Render for interactive use without printing local paths or error objects.
  String get text => _checks
      .map((e) => '[${e['severity']}] ${e['code']}  ${e['message']}')
      .join('\n');

  /// Versioned machine-readable output.
  Map<String, Object> toJson() => {
    'schema': 1,
    'ok': !failed,
    'checks': List.unmodifiable(_checks),
  };

  void _add(String code, String message, {String severity = 'error'}) {
    _checks.add({'code': code, 'severity': severity, 'message': message});
  }
}

/// Validate project inputs without signing, modifying or launching a release.
/// An optional transport is borrowed for an explicitly requested staging test.
Future<ProjectReport> diagnoseProject(
  File file, {
  bool probe = false,
  http.Client? client,
}) async {
  final report = ProjectReport();
  late final UpdateProject project;
  try {
    project = await readProject(file);
  } on FormatException catch (error) {
    report._add('configuration', error.message);
    return report;
  }
  report._add(
    'configuration',
    'Project settings and pubspec agree.',
    severity: 'info',
  );
  final platform = project.runtime.target.split('-').first;
  if (!await Directory(p.join(file.absolute.parent.path, platform)).exists()) {
    report._add(
      'target',
      'Enable the configured Flutter desktop platform or select the matching project.',
    );
  }
  final build = project.build;
  Future<void> requireMember(
    String code,
    String? path, {
    bool directory = false,
  }) async {
    if (path == null) return;
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type !=
        (directory
            ? FileSystemEntityType.directory
            : FileSystemEntityType.file)) {
      report._add(
        code,
        'Provide the configured ${directory ? "directory" : "file"} for $code.',
      );
    }
  }

  for (final field in ['base', 'next']) {
    await requireMember(field, build[field], directory: true);
  }
  for (final field in ['installer', 'autoMapFrom', 'zstdPath']) {
    await requireMember(field, build[field]);
  }
  if (build['aotBuild'] case final Map aot) {
    for (final field in ['installed', 'updated']) {
      await requireMember('aotBuild.$field', aot[field], directory: true);
    }
    await requireMember('aotBuild.previousInstaller', aot['previousInstaller']);
  }
  if (build['out'] case final String out) {
    if (await FileSystemEntity.type(out, followLinks: false) !=
        FileSystemEntityType.notFound) {
      report._add('output', 'Choose a fresh output directory.');
    }
    final parent = Directory(out).parent;
    if (await parent.exists() && build['installer'] is String) {
      try {
        final installer = File(build['installer']);
        if (await installer.exists() &&
            await availableBytes(parent) < await installer.length()) {
          report._add(
            'space',
            'Free space for at least one installer copy at the output location.',
          );
        }
      } on Object {
        report._add(
          'space',
          'Check available space manually before building.',
          severity: 'warning',
        );
      }
    }
  }
  if (probe) {
    if (project.runtime.feed == null) {
      report._add(
        'probe',
        'Use a static HTTPS staging feed for the optional network check.',
      );
    } else if (report.failed) {
      report._add(
        'probe',
        'Fix local requirements before probing.',
        severity: 'warning',
      );
    } else {
      final transport = client ?? http.Client();
      try {
        await _probe(project.runtime, transport, report);
      } on Object {
        report._add(
          'probe',
          'Check HTTPS, feed signature, release identity and staged file availability.',
        );
      } finally {
        if (client == null) transport.close();
      }
    }
  }
  return report;
}

/// Bound a direct HTTPS manifest or one-byte Range probe.
Future<List<int>> readProjectResponse(
  http.Client client,
  Uri uri, {
  int? total,
}) async {
  final abort = Completer<void>();
  const timeout = Duration(seconds: 10);
  final request = http.AbortableRequest('GET', uri, abortTrigger: abort.future)
    ..followRedirects = false;
  request.headers['Accept-Encoding'] = 'identity';
  if (total != null) request.headers['Range'] = 'bytes=0-0';
  final timer = Timer(timeout, () => abort.complete());
  try {
    final response = await client.send(request).timeout(timeout);
    final limit = total == null ? Release.maxManifestBytes : 1;
    if (response.statusCode != (total == null ? 200 : 206) ||
        (response.contentLength ?? 0) > limit ||
        (total != null &&
            response.headers['content-range'] != 'bytes 0-0/$total') ||
        (response.headers['content-encoding'] ?? 'identity') != 'identity') {
      discardBody(response);
      throw const FormatException('Unexpected staging response');
    }
    final bytes = <int>[];
    await consumeBody(response.stream, uri, abort, (part) {
      if (bytes.length + part.length > limit) {
        throw const FormatException('Oversized response');
      }
      bytes.addAll(part);
    }, idleTimeout: timeout);
    if (total != null && bytes.length != 1) {
      throw const FormatException('Expected one byte');
    }
    return bytes;
  } finally {
    timer.cancel();
    if (!abort.isCompleted) abort.complete();
  }
}

Future<void> _probe(
  DesktopConfig config,
  http.Client client,
  ProjectReport report,
) async {
  final url = config.feed!;
  final release = await Release.verify(
    utf8.decode(await readProjectResponse(client, url)),
    SimplePublicKey(base64Decode(config.publicKey), type: KeyPairType.ed25519),
  );
  if (release.app != config.app ||
      release.target != config.target ||
      release.channel != config.channel ||
      release.installer == null) {
    report._add(
      'identity',
      'Stage a signed installer matching this app, target and channel.',
    );
    return;
  }
  final asset = release.installer!;
  try {
    await readProjectResponse(
      client,
      url.resolve(asset.name),
      total: asset.size,
    );
    if (asset.hasZstd) {
      final size = asset.chunks.fold<int>(0, (sum, c) => sum + c.frameSize!);
      await readProjectResponse(
        client,
        url.resolve('${asset.name}.zst'),
        total: size,
      );
    }
    report._add(
      'range',
      'Signed feed matched and the server returned the requested byte range.',
      severity: 'info',
    );
  } on Object {
    report._add(
      'range',
      'Serve the signed files directly with HTTP 206 and a matching Content-Range.',
    );
  }
}
