// Offline signing tool. The private seed is read from stdin, never argv.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/aot_patch.dart';
import 'package:flutter_update_kit/aot_plan.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/pack.dart';
import 'package:flutter_update_kit/runner_patch.dart';
import 'package:flutter_update_kit/src/appimage_build.dart';
import 'package:flutter_update_kit/src/github_releases.dart'
    show releaseFilename;
import 'package:flutter_update_kit/src/object_publication.dart';
import 'package:flutter_update_kit/src/previous_release.dart';
import 'package:flutter_update_kit/src/project_bundle.dart';
import 'package:flutter_update_kit/src/project_config.dart';
import 'package:flutter_update_kit/src/project_doctor.dart';
import 'package:flutter_update_kit/src/publication.dart';
import 'package:flutter_update_kit/src/remote_publication.dart';
import 'package:flutter_update_kit/src/windows_build.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

// FormatException from the base64 decoder can include the original input.
// Only emit a fixed diagnostic for malformed private material.
Future<SimpleKeyPair> _signer(String seed) async {
  try {
    final bytes = base64Decode(seed.trim());
    if (bytes.length == 32) return await Ed25519().newKeyPairFromSeed(bytes);
  } on FormatException {
    // Do not propagate the decoder's source text.
  }
  throw const FormatException('Expected a base64-encoded 32-byte signing seed');
}

SimplePublicKey _verificationKey(String encoded) {
  final bytes = base64Decode(encoded);
  if (bytes.length != 32) {
    throw const FormatException('Expected a 32-byte Ed25519 public key');
  }
  return SimplePublicKey(bytes, type: KeyPairType.ed25519);
}

Future<String> _credentialInput(int limit) async {
  if (stdin.hasTerminal) {
    throw const FormatException('Use redirected credential input');
  }
  final data = <int>[];
  await for (final chunk in stdin) {
    if (data.length + chunk.length > limit || chunk.any((b) => b > 127)) {
      throw const FormatException('Invalid credential input');
    }
    data.addAll(chunk);
  }
  return ascii.decode(data);
}

Future<List<String>> _readSeeds() async {
  return const LineSplitter()
      .convert(await _credentialInput(4096))
      .map((v) => v.trim())
      .where((v) => v.isNotEmpty)
      .toList();
}

Future<SimpleKeyPair> _singleSigner() async {
  final seeds = await _readSeeds();
  if (seeds.length != 1) {
    throw const FormatException('Expected one signing seed');
  }
  return _signer(seeds.single);
}

Release _fit(Release release) {
  final selected = release.fitForPublication();
  if (!identical(selected, release)) {
    stderr.writeln(
      'Manifest limit reached. Using the complete installer without a range map.',
    );
  }
  return selected;
}

// Resolve the bundled publisher tools through the package installation.
// The caller's working directory must never select the Python scripts.
Future<void> _sparkle(List<String> args, {required bool verify}) async {
  SparkleProject? project;
  if (!verify && args.length == 3) {
    project = await readSparkleProject(File(args[2]));
    if (project == null) {
      throw const FormatException('Expected a Sparkle project');
    }
    args = [
      'release',
      'macos',
      project.sdk,
      project.before,
      project.after,
      project.out,
      project.feed.resolve('.').toString(),
    ];
  }
  if (args.length != (verify ? 3 : 7)) {
    stderr.writeln(
      verify ? 'update_kit verify-sparkle SDK ARCHIVES < seed' : 'update_kit release macos SDK BEFORE.app AFTER.app OUT HTTPS_PREFIX < seed',
    );
    exitCode = 64;
    return;
  }
  if (!Platform.isMacOS) {
    throw UnsupportedError('Sparkle packaging requires macOS');
  }
  final lib = await Isolate.resolvePackageUri(
    Uri.parse('package:flutter_update_kit/flutter_update_kit.dart'),
  );
  if (lib == null || lib.scheme != 'file') {
    throw StateError('Use dart run with the installed publisher package');
  }
  final script = File.fromUri(
    lib.resolve(verify ? '../tool/verify_sparkle.py' : '../tool/pack_macos.py'),
  );
  if (!await script.exists()) {
    throw StateError('Missing bundled Sparkle publisher');
  }
  final sdk = Directory(args[verify ? 1 : 2]).absolute;
  for (final name in [
    'sign_update',
    'BinaryDelta',
    if (!verify) 'generate_appcast',
  ]) {
    final program = File(p.join(sdk.path, name));
    if (!await program.exists() || (await program.stat()).mode & 0x49 == 0) {
      throw FormatException('Missing Sparkle SDK executable $name');
    }
  }
  final key = await _singleSigner();
  final public = base64Encode((await key.extractPublicKey()).bytes);
  if (project != null && public != project.publicKey) {
    throw const FormatException('Signer differs from the Sparkle project');
  }
  final work = await Directory.systemTemp.createTemp('kit-sparkle-');
  try {
    final private = File(p.join(work.path, 'signer.key'));
    await private.create(exclusive: true);
    final mode = await Process.run('/bin/chmod', ['600', private.path]);
    if (mode.exitCode != 0 || (await private.stat()).mode & 0x3f != 0) {
      throw StateError('Cannot prepare a private Sparkle signing file');
    }
    await private.writeAsString(
      base64Encode(await key.extractPrivateKeyBytes()),
      flush: true,
    );
    await runPackager(
      '/usr/bin/python3',
      [
        '-B',
        '-E',
        '-s',
        script.path,
        sdk.path,
        private.path,
        if (verify) ...[
          Directory(args[2]).absolute.path,
          '--require-signed-feed',
        ] else ...[
          for (final path in args.sublist(3, 6)) Directory(path).absolute.path,
          args[6],
        ],
        '--expected-public-key',
        public,
        if (project != null) ...[
          '--expected-identifier',
          project.app,
          '--expected-version',
          project.version,
          '--expected-target',
          project.target,
          if (project.requireStaple) '--require-staple',
        ],
      ],
      work,
      {
        'HOME': work.path,
        'TMPDIR': '${work.path}/',
        'PATH': '/usr/bin:/bin:/usr/sbin:/sbin',
      },
    );
    stdout.writeln(
      verify
          ? 'Verified signed Sparkle appcast and rebuilt app'
          : 'Prepared signed Sparkle appcast with verified delta',
    );
  } finally {
    await work.delete(recursive: true);
  }
}

Future<void> _exportBuild(List<String> args) async {
  final format = args.length >= 2 ? args[1] : '';
  final length = switch (format) {
    'web' || 'web-zip' || 'apk' || 'aab' || 'ipa' || 'pkg' || 'dmg' => 4,
    'tar.gz' || 'deb' || 'windows-zip' => 6,
    'rpm' || 'msi' || 'msix' => 7,
    _ => 0,
  };
  if (args.length != length) {
    stderr.writeln(
      'update_kit export FORMAT INPUT NEW_OUT [PROJECT RUNNER [LICENSE_ID|TOOL]]',
    );
    exitCode = 64;
    return;
  }
  final lib = await Isolate.resolvePackageUri(
    Uri.parse('package:flutter_update_kit/flutter_update_kit.dart'),
  );
  if (lib == null || lib.scheme != 'file') {
    throw StateError('Use dart run with the installed publisher package');
  }
  final script = File.fromUri(lib.resolve('../tool/export_build.py'));
  final source = Directory(args[2]).absolute;
  final dest = Directory(args[3]).absolute;
  if (await source.exists()) {
    final from = await source.resolveSymbolicLinks();
    var ancestor = dest.parent;
    while (!await ancestor.exists()) {
      if (p.equals(ancestor.path, ancestor.parent.path)) {
        throw const FormatException('Missing output volume');
      }
      ancestor = ancestor.parent;
    }
    final to = await ancestor.resolveSymbolicLinks();
    if (p.equals(from, to) || p.isWithin(from, to)) {
      throw const FormatException('Choose an output outside the build');
    }
  }
  await _stageOutput(dest, (output) async {
    final metadata = <String>[];
    var input = source;
    if (length > 4) {
      final project = await readProject(File(args[4]));
      input = await Directory(p.join(output.path, '.payload')).create();
      await stageDesktopBundle(project.runtime, source, args[5], input);
      metadata.addAll([
        project.runtime.app,
        project.build['version'],
        project.runtime.target,
        args[5],
        length == 7 ? args[6] : '',
      ]);
    }
    final env = Platform.environment;
    await runPackager(
      Platform.isWindows ? 'python.exe' : '/usr/bin/python3',
      ['-I', '-B', script.path, format, input.path, ...metadata],
      output,
      {
        'HOME': output.path,
        if (Platform.isWindows) ...{
          'SystemRoot': env['SystemRoot']!,
          'PATH': env['PATH']!,
          'TMP': output.path,
          'TEMP': output.path,
        } else
          'PATH': '/usr/bin:/bin:/usr/sbin:/sbin',
      },
    );
    final item = await output.list(followLinks: false).single;
    if (format == 'web'
        ? item is! Directory
        : item is! File || await item.length() == 0) {
      throw const FormatException('Unexpected build export');
    }
  });
  stdout.writeln(
    jsonEncode({
      'format': format,
      'published': false,
      'signatureVerified': false,
    }),
  );
}

Future<void> main(List<String> args) async {
  if (args.isNotEmpty && args.first == 'export') return _exportBuild(args);

  if (args.isNotEmpty && args.first == 'verify-remote') {
    final options = args.skip(4).toSet();
    if (args.length != 4 + options.length ||
        options.difference({
          '--live',
          '--json',
          '--get-urls-stdin',
        }).isNotEmpty) {
      stderr.writeln(
        'update_kit verify-remote MANIFEST PUBLIC HTTPS_FEED [--live] [--json] [--get-urls-stdin]',
      );
      exitCode = 64;
      return;
    }
    void report(String message) {
      if (options.contains('--json')) {
        stdout.writeln(jsonEncode({'verified': false, 'message': message}));
      } else {
        stderr.writeln(message);
      }
    }

    final feed = Uri.tryParse(args[3]);
    if (feed == null) {
      report('Invalid HTTPS feed URL');
      exitCode = 64;
      return;
    }
    late final Publication source;
    try {
      source = await Publication.open(File(args[1]), _verificationKey(args[2]));
    } on Exception {
      report('Check the signed manifest and public key');
      exitCode = 1;
      return;
    }
    Map<String, String>? grants;
    if (options.contains('--get-urls-stdin')) {
      try {
        grants = Map<String, String>.from(
          jsonDecode(await _credentialInput(128 * 1024)),
        );
      } on Object {
        report('Supply temporary GET URLs as a JSON object on stdin');
        exitCode = 64;
        return;
      }
    }
    final client = http.Client();
    try {
      await verifyRemoteAssets(
        source,
        feed,
        client,
        live: options.contains('--live'),
        getGrants: grants,
      );
      stdout.writeln(
        jsonEncode({
          'verified': true,
          'version': source.release.version,
          'sequence': source.release.sequence,
        }),
      );
    } on FormatException catch (error) {
      report(error.message);
      exitCode = 1;
    } finally {
      client.close();
    }
    return;
  }
  if (args.isNotEmpty && args.first == 'fetch-previous') {
    final repository =
        args.length >= 5 && const {'--gitlab', '--gitea'}.contains(args[2]);
    final private = repository
        ? args.length == 6 && args.last == '--token-stdin'
        : args.length == 5 && args.last == '--github-token-stdin';
    if ((!private && args.length != (repository ? 5 : 4)) ||
        (private &&
            ((!repository && args[2] != '--feed') || stdin.hasTerminal)) ||
        args[3].startsWith('--') ||
        args[3].trim().isEmpty ||
        (args[2].startsWith('--') && args[2] != '--feed' && !repository)) {
      stderr.writeln(
        'update_kit fetch-previous PROJECT MANIFEST|--feed CACHE [--github-token-stdin] or PROJECT --gitlab|--gitea CACHE API [--token-stdin]',
      );
      exitCode = 64;
      return;
    }
    final project = await readProject(File(args[1]));
    final client = repository || args[2] == '--feed' ? http.Client() : null;
    late final token = _credentialInput(4096).then((value) => value.trim());

    try {
      final previous = await fetchPrevious(
        project,
        Directory(args[3]),
        manifest: client == null ? File(args[2]) : null,
        accessToken: private ? () async => token : null,
        repositoryApi: repository ? Uri.parse(args[4]) : null,
        gitlab: args[2] == '--gitlab',
        client: client,
      );
      stdout.writeln(
        jsonEncode(
          previous == null
              ? {'available': false, 'reason': 'no-installer'}
              : {
                  'available': true,
                  'cached': previous.cached,
                  'version': previous.version,
                  'sha256': previous.digest,
                  'autoMapFrom': previous.file.path,
                },
        ),
      );
    } on Object {
      stderr.writeln(
        'Check the repository, credentials, signed baseline identity and cached installer digest.',
      );
      exitCode = 1;
    } finally {
      client?.close();
    }
    return;
  }
  if (args.isNotEmpty && args.first == 'verify-sparkle') {
    return _sparkle(args, verify: true);
  }
  if (args.length >= 2 && args.first == 'release' && args[1] == 'macos') {
    return _sparkle(args, verify: false);
  }
  if (args.isNotEmpty && args.first == 'release') {
    UpdateProject? loaded;
    if (args.length == 3) {
      final project = loaded = await readProject(File(args[2]));
      final packaging = project.build['packaging'] as Map<String, String>?;
      if (packaging == null) {
        throw const FormatException(
          'Configure packaging paths or supply bundle arguments',
        );
      }
      args = [
        ...args,
        packaging['bundle']!,
        packaging['runner']!,
        if (project.build['format'] == 'appimage') packaging['icon']!,
        packaging['tool']!,
        if (project.build['format'] == 'appimage') packaging['runtime']!,
      ];
    }
    if (args.length != 8 && args.length != 6) {
      stderr.writeln(
        'update_kit release windows-x64 PROJECT BUNDLE RUNNER ISCC.exe|makensis.exe < seed',
      );
      stderr.writeln(
        'update_kit release TARGET PROJECT BUNDLE RUNNER PNG APPIMAGETOOL RUNTIME < seed',
      );
      exitCode = 64;
      return;
    }
    final project = loaded ?? await readProject(File(args[2]));
    final config = project.build;
    final profile = switch (config['format']) {
      'inno' => WindowsInstaller.inno,
      'nsis' => WindowsInstaller.nsis,
      _ => null,
    };
    if (project.runtime.target != args[1] ||
        (profile == null
            ? args.length != 8 || config['format'] != 'appimage'
            : args.length != 6)) {
      throw const FormatException(
        'Choose the configured release target and matching packager',
      );
    }
    await _stageOutput(Directory(config['out']).absolute, (output) async {
      await _writeRelease(
        config,
        output,
        publicKey: project.runtime.publicKey,
        generateInstaller: () => profile != null
            ? buildWindowsInstaller(
                format: profile,
                options: config['windows'],
                config: project.runtime,
                bundle: Directory(args[3]),
                runner: args[4],
                compiler: File(args[5]),
                output: output,
              )
            : buildAppImage(
                config: project.runtime,
                bundle: Directory(args[3]),
                runner: args[4],
                icon: File(args[5]),
                tool: File(args[6]),
                runtime: File(args[7]),
                output: output,
              ),
      );
      final expected = {p.basename(config['installer']), 'update.json'};
      if (config['zstdPath'] != null) {
        expected.add('${p.basename(config['installer'])}.zst');
      }
      await for (final node in output.list(followLinks: false)) {
        if (node is! File || !expected.contains(p.basename(node.path))) {
          throw const FormatException('Unexpected file in release output');
        }
      }
    });
    stdout.writeln('Prepared ${config['format']} release with signed manifest');
    return;
  }
  if (args.isNotEmpty && args.first == 'doctor') {
    final flags = args.skip(2).toSet();
    if (args.length < 2 ||
        args[1].startsWith('-') ||
        flags.length != args.length - 2 ||
        flags.difference({'--json', '--probe'}).isNotEmpty) {
      stderr.writeln('update_kit doctor update_kit.yaml [--json] [--probe]');
      exitCode = 64;
      return;
    }
    final report = await diagnoseProject(
      File(args[1]),
      probe: flags.contains('--probe'),
    );
    stdout.writeln(flags.contains('--json') ? jsonEncode(report) : report.text);
    if (report.failed) exitCode = 1;
    return;
  }
  if (args.isNotEmpty && args.first == 'init') {
    if (args.length != 6) {
      stderr.writeln(
        'update_kit init DIRECTORY APP TARGET|auto HTTPS_FEED PUBLIC_KEY',
      );
      stderr.writeln(
        'Generate a key separately with update_kit keygen > NEW_PRIVATE_FILE and supply only its public output.',
      );
      exitCode = 64;
      return;
    }
    try {
      await initProject(Directory(args[1]), args[2], args[3], args[4], args[5]);
      stdout.writeln(
        'Created update_kit.yaml. Run runtime-config before building.',
      );
    } on FormatException catch (error) {
      stderr.writeln(error.message);
      exitCode = 1;
    } on FileSystemException {
      stderr.writeln(
        'Could not create update_kit.yaml. Check directory access and existing files.',
      );
      exitCode = 1;
    }
    return;
  }
  if (args.isNotEmpty && args.first == 'runner-patch') {
    final adaptive = args.length == 10 && args.last == '--adaptive';
    if ((!adaptive && args.length != 9) || stdin.hasTerminal) {
      throw ArgumentError(
        'runner-patch windows|linux APP ENTRY BASE_DIR NEXT_DIR BASE_VERSION NEXT_VERSION OUT [--adaptive] < seed',
      );
    }
    final patch = await buildRunnerPatch(
      target: args[1],
      adaptive: adaptive,
      app: args[2],
      entry: args[3],
      installed: Directory(args[4]),
      updated: Directory(args[5]),
      current: args[6],
      version: args[7],
      signer: await _singleSigner(),
    );
    final file = await File(args[8]).create(exclusive: true);
    await file.writeAsBytes(patch, flush: true);
    stdout.writeln('Signed runner patch (${patch.length} bytes)');
    return;
  }
  if (args.isNotEmpty && args.first == 'aot-patch') {
    final adaptive = args.length == 6 && args.last == '--adaptive';
    if ((!adaptive && args.length != 5) || stdin.hasTerminal) {
      throw ArgumentError(
        'aot-patch BASE.app NEXT.app SEQUENCE OUT [--adaptive] < seed',
      );
    }
    final patch = await buildMacAotPatch(
      installed: Directory(args[1]),
      updated: Directory(args[2]),
      sequence: int.parse(args[3]),
      adaptive: adaptive,
      signer: await _singleSigner(),
    );
    final file = await File(args[4]).create(exclusive: true);
    await file.writeAsBytes(patch, flush: true);
    final codec = ascii.decode(patch.take(8).toList()) == 'FUKAOT01'
        ? 'xor'
        : switch (patch[187]) {
            1 => 'shift',
            2 => 'full',
            3 => 'blocks',
            _ => throw StateError('Unknown AOT format'),
          };
    stdout.writeln('Signed AOT patch (${patch.length} bytes, $codec)');
    return;
  }
  if (args.length >= 4 && args.first == 'bind-service') {
    stdout.write(
      generateServiceBinding(
        await File(args[1]).readAsString(),
        args[2],
        args.skip(3).toSet(),
      ),
    );
    return;
  }
  if (args.length == 3 && args.first == "bind") {
    stdout.write(generateBinding(await File(args[1]).readAsString(), args[2]));
    return;
  }
  if (args.length == 1 && args.first == 'keygen') {
    if (stdout.hasTerminal) {
      throw StateError('Redirect stdout to a protected key file');
    }
    final pair = await Ed25519().newKeyPair();
    stderr.writeln(
      'Public key: ${base64Encode((await pair.extractPublicKey()).bytes)}',
    );
    stdout.writeln(base64Encode(await pair.extractPrivateKeyBytes()));
    return;
  }
  if (args.length >= 2 && args.first == 'publish' && args[1] == '--provider') {
    const usage =
        'publish --provider github|local|static|s3|r2|minio|b2|azure MANIFEST PUBLIC DEST [--dry-run] '
        '[--promote] [--private-reads] [--previous-public-key KEY]';
    if (args.length < 6 ||
        args[5].trim().isEmpty ||
        args[5].startsWith('--') ||
        !const {
          'github',
          'static',
          'local',
          ...objectProviders,
        }.contains(args[2])) {
      stderr.writeln(usage);
      exitCode = 64;
      return;
    }
    final flags = <String>{};
    SimplePublicKey? previous;
    for (var i = 6; i < args.length; i++) {
      final option = args[i];
      if (!flags.add(option) ||
          !(option == '--dry-run' ||
              (objectProviders.contains(args[2]) &&
                  (option == '--promote' || option == '--private-reads')) ||
              (args[2] == 'static' &&
                  (option == '--promote' ||
                      option == '--previous-public-key')))) {
        stderr.writeln(usage);
        exitCode = 64;
        return;
      }
      if (option == '--previous-public-key') {
        try {
          if (++i == args.length) throw const FormatException();
          final bytes = base64Decode(args[i]);
          if (bytes.length != 32) throw const FormatException();
          previous = SimplePublicKey(bytes, type: KeyPairType.ed25519);
        } on FormatException {
          stderr.writeln('Expected the previous base64 Ed25519 public key');
          exitCode = 64;
          return;
        }
      }
    }
    if (args[2] == 'github') {
      return main(['publish', ...args.skip(3)]);
    }
    late final Publication source;
    try {
      source = await Publication.open(File(args[3]), _verificationKey(args[4]));
    } on Exception {
      stderr.writeln('Check the signed manifest and public key');
      exitCode = 1;
      return;
    }
    late final destination = Directory(args[5]).absolute;
    final dry = flags.contains('--dry-run');
    final promote = flags.contains('--promote');
    if (objectProviders.contains(args[2])) {
      final client = http.Client();
      try {
        final private = flags.contains('--private-reads');
        final input = dry
            ? <String, dynamic>{}
            : jsonDecode(await _credentialInput(128 * 1024))
                  as Map<String, dynamic>;
        if (private &&
            !dry &&
            (input.length != 2 ||
                input['get'] is! Map ||
                input['put'] is! Map)) {
          throw const FormatException();
        }
        final grants = Map<String, String>.from(
          private && !dry ? input['put'] : input,
        );
        await publishObjects(
          source,
          Uri.parse(args[5]),
          args[2],
          client,
          promote: promote,
          preview: dry,
          grants: grants,
          getGrants: private && !dry
              ? Map<String, String>.from(input['get'])
              : null,
        );
      } on Object {
        stderr.writeln(
          'Verify the current policy, temporary grants, conditional writes and HTTPS reads before retrying.',
        );
        exitCode = 1;
        return;
      } finally {
        client.close();
      }
    } else if (args[2] == 'local') {
      if (await FileSystemEntity.type(destination.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw const FormatException('Use a fresh local export directory');
      }
      if (dry) {
        await source.verifyFiles();
      } else {
        await _stageOutput(destination, source.exportTo);
      }
    } else {
      await source.publishDirectory(
        destination,
        promote: promote,
        preview: dry,
        previousPublicKey: previous,
      );
    }
    stdout.writeln(
      jsonEncode({
        'provider': args[2],
        'dryRun': dry,
        'version': source.release.version,
        'operation': args[2] == 'local'
            ? 'export'
            : promote
            ? 'promote'
            : 'stage',
      }),
    );
    return;
  }
  final preview =
      args.length == 5 && args.first == 'publish' && args.last == '--dry-run';
  if (preview ||
      (args.length == 3 && args.first == 'verify') ||
      (args.length == 4 &&
          ['publish', 'promote', 'gate', 'withdraw'].contains(args.first))) {
    final manifest = File(args[1]).absolute;
    final key = SimplePublicKey(
      base64Decode(args[2]),
      type: KeyPairType.ed25519,
    );
    final publication = await Publication.open(manifest, key);
    final release = publication.release;
    if (args.first == 'withdraw') {
      // A missing or damaged release asset must not prevent withdrawal.
      // This path signs a policy only. Normal publishing still checks all assets.
      final config = jsonDecode(await File(args[3]).readAsString());
      if (config is! Map<String, dynamic> ||
          config['app'] != release.app ||
          config['channel'] != release.channel ||
          config['target'] != release.target ||
          config['version'] != release.version ||
          config['sequence'] is! int ||
          config['versions'] is! List ||
          (config['versions'] as List).any((item) => item is! String)) {
        throw const FormatException('Withdrawal must match the signed feed');
      }
      final next = release.withRevocations(
        nextSequence: config['sequence'],
        versions: Set<String>.from(config['versions']),
      );
      final signer = await _singleSigner();
      if ((await signer.extractPublicKey()) != key) {
        throw const FormatException('Withdrawal requires the current feed key');
      }
      stdout.writeln(await _fit(next).sign(signer));
      return;
    }
    final assets = await publication.verifyFiles();
    if (args.first == 'verify') {
      stdout.writeln(
        jsonEncode({
          'version': release.version,
          'files': assets.map(p.basename).toList(),
        }),
      );
      return;
    }
    if (args.first == 'gate' || args.first == 'promote') {
      final config = jsonDecode(
        await File(args[3]).readAsString(),
      ) as Map<String, dynamic>;
      final next = args.first == 'gate'
          ? release.withHealth(
              RolloutHealth(
                version: config['version'],
                samples: config['samples'],
                failures: config['failures'],
                minimumSamples: config['minimumSamples'],
                maxFailureBasisPoints: config['maxFailureBasisPoints'],
              ),
              nextSequence: config['sequence'],
              requestedRollout: config['rollout'],
            )
          : release.promote(
              toChannel: config['channel'],
              toVersion: config['version'],
              nextSequence: config['sequence'],
              rollout: config['rollout'] ?? 100,
            );
      final signer = await _singleSigner();
      stdout.writeln(await _fit(next).sign(signer));
      return;
    }
    final repository = args[3];
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$')
        .hasMatch(repository)) {
      throw ArgumentError('Expected owner/repository');
    }
    final version = 'v${release.version}';
    if (preview) {
      final sizes = <String, int>{};
      for (final path in assets) {
        sizes[p.basename(path)] = await File(path).length();
      }
      stdout.writeln(
        jsonEncode({
          'dryRun': true,
          'draft': true,
          'repository': repository,
          'tag': version,
          'app': release.app,
          'channel': release.channel,
          'target': release.target,
          'sequence': release.sequence,
          'files': sizes,
          'totalBytes': sizes.values.fold<int>(0, (a, b) => a + b),
        }),
      );
      return;
    }
    final result = await Process.run('gh', [
      'release',
      'create',
      version,
      '--verify-tag',
      '--draft',
      '--repo',
      repository,
      '--title',
      version,
      '--notes',
      release.notes,
      ...assets,
    ]);
    if (result.exitCode != 0) {
      throw StateError('GitHub draft failed: ${result.stderr}');
    }
    stdout.write(result.stdout);
    return;
  }
  if (args.length == 5 && args.first == 'seal') {
    final key = await _singleSigner();
    stdout.writeln(
      await signBundle(Directory(args[1]), args[2], args[3], args[4], key),
    );
    return;
  }
  if (args.length == 4 && args.first == 'check-bundle') {
    final project = await readProject(File(args[1]));
    await checkDesktopBundle(project.runtime, Directory(args[2]), args[3]);
    stdout.writeln('Desktop target and bundled settings match the project');
    return;
  }
  if (args.length == 2 && args.first == 'runtime-config') {
    final project = await readProject(File(args.last));
    stdout.writeln(jsonEncode(project.runtime));
    return;
  }
  if (args.length != 2 ||
      !['sign', 'plan', 'pack', 'build'].contains(args.first)) {
    stderr.writeln(
      'update_kit export FORMAT INPUT NEW_OUT [PROJECT RUNNER [LICENSE_ID|TOOL]]\n'
      'update_kit release TARGET PROJECT < private.key\n'
      'update_kit release macos PROJECT < private.key\n'
      'update_kit fetch-previous PROJECT MANIFEST|--feed CACHE\n'
      'update_kit publish --provider github|local|static|s3|r2|minio|b2|azure MANIFEST PUBLIC DEST [--dry-run] [--promote] [--private-reads]\n'
      'update_kit publish out/update.json publicKey owner/repo [--dry-run]\nupdate_kit verify update.json publicKey\nupdate_kit verify-remote MANIFEST PUBLIC HTTPS_FEED [--live] [--json] [--get-urls-stdin]\nupdate_kit bind entry.dart ClassName\nupdate_kit gate|promote|withdraw update.json publicKey config.json < private.key\nupdate_kit plan|pack|build config.json|update_kit.yaml\nupdate_kit runtime-config update_kit.yaml\nupdate_kit check-bundle update_kit.yaml BUNDLE RUNNER\nupdate_kit seal root app version entry < private.key\nupdate_kit keygen > private.key\nupdate_kit sign release.json < private.key > update.json',
    );
    exitCode = 64;
    return;
  }
  final input = File(args.last);
  final project = const {'.yaml', '.yml'}.contains(p.extension(input.path))
      ? await readProject(input)
      : null;
  final config =
      project?.build ??
      jsonDecode(await input.readAsString()) as Map<String, dynamic>;
  if (project != null) {
    if (config['format'] != null) {
      throw ArgumentError('Use release for generated packages');
    }
    if (args.first == 'sign') {
      throw ArgumentError('Use build or pack with a desktop project');
    }
    if (config['base'] == null ||
        config['next'] == null ||
        (args.first != 'plan' && config['out'] == null)) {
      throw ArgumentError(
        'Expected build.base, build.next and an output path for packaging',
      );
    }
  }
  validateMapSettings(config);
  if (args.first != 'plan' && config['autoMapFrom'] != null) {
    final previous = config['autoMapFrom'];
    final installer = config['installer'];
    if (previous is! String ||
        installer is! String ||
        config['fastCdc'] == true ||
        (config['zstdPath'] != null && args.first != 'build') ||
        config['aotBuild']?['previousInstaller'] != null ||
        await FileSystemEntity.identical(previous, installer)) {
      throw ArgumentError(
        'autoMapFrom requires a separate installer, no explicit map and build for optional zstdPath',
      );
    }
  }
  if (args.first == 'sign') return _writeRelease(config, null);

  final next = Directory(config['next']);
  final result = await plan(
    Directory(config['base']),
    next,
    entry: config['entry'],
    serviceFunctions: Set<String>.from(config['serviceFunctions'] ?? const []),
    restoreAssets: config['restoreAssets'] == true,
    assets: Set<String>.from(config['assets'] ?? const []),
  );
  final report = jsonEncode({
    'delivery': result.delivery.name,
    'changes': result.changes,
    'reason': result.reason,
  });
  if (args.first == 'plan') {
    stdout.writeln(report);
    return;
  }
  stderr.writeln(report);
  if (result.delivery == Delivery.unchanged) return;
  if (config['module'] != null || config['aot'] != null) {
    throw ArgumentError('pack selects the module or AOT payload');
  }
  final destination = Directory(config['out']).absolute;
  await _stageOutput(destination, (output) async {
    final file = await pack(result, next, output);
    if (file != null) {
      if (config['baseline'] == null) {
        throw ArgumentError('Expected bundled baseline version');
      }
      config['module'] = file.path;
    }
    if (config['installer'] case final String path) {
      if (config['aotBuild'] case {'previousInstaller': final String seed}
          when file == null) {
        if (await FileSystemEntity.identical(seed, path)) {
          throw ArgumentError('Expected a separate previous installer');
        }
      }
      config['installer'] = (await File(
        path,
      ).copy(p.join(output.path, p.basename(path)))).path;
      config['differential'] = config['disableInstallerMap'] != true;
    }
    await _writeRelease(config, output, publicKey: project?.runtime.publicKey);
  });
}

Future<void> _stageOutput(
  Directory destination,
  Future<void> Function(Directory) stage,
) async {
  Future<void> requireFreshOutput() async {
    if (await FileSystemEntity.type(destination.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw ArgumentError('Use a fresh output directory');
    }
  }

  await requireFreshOutput();
  await destination.parent.create(recursive: true);
  final output = await destination.parent.createTemp('.update-kit-');
  var committed = false;
  try {
    await stage(output);
    await requireFreshOutput();
    await output.rename(destination.path);
    committed = true;
  } finally {
    if (!committed && await output.exists()) {
      await output.delete(recursive: true);
    }
  }
}

// Rename only files generated inside the private staging directory.
// Publish distinct basenames for every build on a static feed.
String _assetName(Map<String, dynamic> config, String name) {
  if (config['versionedAssets'] != true) return name;
  final value = 'v${config['version']}-${config['sequence'] ?? 0}-$name';
  if (!releaseFilename.hasMatch(value)) {
    throw const FormatException('Invalid or oversized versioned filename');
  }
  return value;
}

Future<void> _writeRelease(
  Map<String, dynamic> config,
  Directory? output, {
  String? publicKey,
  Future<File> Function()? generateInstaller,
}) async {
  Future<Artifact?> asset(String field) async {
    final path = config[field] as String?;
    return path == null
        ? null
        : await Artifact.fromFile(
            File(path),
            zstdPath: field == 'installer' && config['autoMapFrom'] == null
                ? config['zstdPath']
                : null,
            fastCdc: config['fastCdc'] == true && field == 'installer',
            differential:
                (config['differential'] == true ||
                    config['autoMapFrom'] != null) &&
                field == 'installer',
          );
  }

  validateMapSettings(config);
  final secrets = await _readSeeds();
  final build = config['aotBuild'] as Map<String, dynamic>?;
  if (secrets.length != (build == null ? 1 : 2) ||
      (build != null && output == null)) {
    throw ArgumentError(
      'Supply a manifest seed, plus a separate runner seed only for an AOT build',
    );
  }
  final key = await _signer(secrets.first);
  if (publicKey != null &&
      base64Encode((await key.extractPublicKey()).bytes) != publicKey) {
    throw const FormatException(
      'Manifest signer differs from the desktop project public key',
    );
  }
  if (generateInstaller != null) {
    config['installer'] = (await generateInstaller()).path;
    config['differential'] = config['disableInstallerMap'] != true;
  }
  if (config['versionedAssets'] == true) {
    if (output == null) {
      throw ArgumentError('Versioned files need a staged release');
    }
    for (final field in ['installer', 'module']) {
      if (config[field] case final String path) {
        if (!p.equals(p.dirname(path), output.path)) {
          throw const FormatException('Expected a staged asset');
        }
        final name = _assetName(config, p.basename(path));
        config[field] = (await File(path).rename(p.join(output.path, name)))
            .path;
      }
    }
  }
  var installer = await asset('installer');
  final module = await asset('module');
  Release describe(Artifact? code, {Artifact? candidate}) => Release(
    app: config['app'],
    channel: config['channel'],
    target: config['target'],
    version: config['version'],
    rollout: config['rollout'] ?? 100,
    notes: config['notes'] ?? '',
    abi: config['abi'],
    mandatory: config['mandatory'] ?? false,
    sequence: config['sequence'] ?? 0,
    revoked: Set<String>.from(config['revoked'] ?? const []),
    mandatoryAfter: config['mandatoryAfter'] == null
        ? null
        : DateTime.parse(config['mandatoryAfter']),
    baseline: config['baseline'],
    module: module,
    aot: code,
    installer: candidate ?? installer,
    sparkle: config['sparkle'] ?? false,
  );
  final manualPatch = await asset('aot');
  TransferEstimate? automatic;
  if (config['autoMapFrom'] case final String previous) {
    final choice = await _chooseMap(
      installer!,
      File(config['installer']),
      File(previous),
      (asset) => describe(manualPatch, candidate: asset),
      requestCost: config['mapRequestCostBytes'] ?? transferRequestCost,
      zstdPath: config['zstdPath'],
    );
    installer = choice.asset;
    automatic = choice.estimate;
  }
  if (build != null) {
    final runnerKey = await _signer(secrets.last);
    if ((await runnerKey.extractPublicKey()) ==
        (await key.extractPublicKey())) {
      throw ArgumentError('Use separate keys for the feed and runner');
    }
    if (config['module'] == null) {
      final nativeBytes = build['nativeBytes'] as int?;
      var size = automatic?.bytes ?? installer?.size;
      TransferEstimate? estimate = automatic;
      if (build['previousInstaller'] case final String path) {
        if (installer == null) {
          throw ArgumentError('Expected a separate previous installer');
        }
        // A budget-compacted map cannot actually supply a differential.
        final published = describe(null).fitForPublication().installer!;
        estimate = await published.estimateTransfer(reuseFrom: File(path));
        size = estimate.bytes;
      } else if (build['previousInstaller'] != null) {
        throw ArgumentError('Expected a previous installer path');
      }
      final candidate = await planAot(
        target: config['target'],
        installed: Directory(build['installed']),
        updated: Directory(build['updated']),
        entry: build['entry'],
        app: config['app'],
        current: config['baseline'],
        version: config['version'],
        sequence: config['sequence'],
        signer: runnerKey,
        adaptive: build['adaptive'] == true,
        nativeBytes: size != null && (nativeBytes == null || nativeBytes > size)
            ? size
            : nativeBytes,
      );
      final bytes = candidate.patch;
      stderr.writeln(
        jsonEncode({
          'delivery': bytes == null ? 'native' : 'aot',
          'reason': candidate.reason,
          'patchBytes': bytes?.length,
          if (estimate != null) ...{
            'installerBytes': estimate.bytes,
            'installerRequests': estimate.requests,
            'differential': estimate.differential,
          },
        }),
      );
      if (bytes != null) {
        final file = await File(
          p.join(output!.path, _assetName(config, 'code.aot')),
        ).create(exclusive: true);
        await file.writeAsBytes(bytes, flush: true);
        config['aot'] = file.path;
      }
    }
  }
  final release = describe(manualPatch ?? await asset('aot'));
  final selected = _fit(release);
  final envelope = await selected.sign(key);
  if (output != null &&
      !identical(selected, release) &&
      release.installer!.hasZstd) {
    // Only remove a sidecar just generated in this build's private workspace.
    await File(p.join(output.path, '${release.installer!.name}.zst')).delete();
  }
  if (output == null) {
    stdout.writeln(envelope);
  } else {
    await File(p.join(output.path, 'update.json'))
        .writeAsString(envelope, flush: true);
  }
}

// Compare only publishable descriptors. Use body bytes for the AOT decision
// and include manifest size and request overhead when choosing a range map.
Future<({Artifact asset, TransferEstimate estimate})> _chooseMap(
  Artifact fixed,
  File installer,
  File seed,
  Release Function(Artifact) describe, {
  required int requestCost,
  String? zstdPath,
}) async {
  // Automatic compression only runs inside the private build directory.
  // Compare the same boundaries with and without their frame descriptors.
  final scanned = await Artifact.fromFile(
    installer,
    fastCdc: true,
    zstdPath: zstdPath,
  );
  final chunks = !scanned.hasZstd
      ? scanned
      : Artifact(
          scanned.name,
          scanned.size,
          scanned.digest,
          chunks: [
            for (final c in scanned.chunks) ContentChunk(c.size, c.digest),
          ],
        );
  if (fixed.digest != chunks.digest || fixed.size != chunks.size) {
    throw const FileSystemException('Installer changed during planning');
  }
  final full = Artifact(fixed.name, fixed.size, fixed.digest);
  final plans = <String, Object>{};
  int? best;
  late ({Artifact asset, TransferEstimate estimate}) winner;
  late String strategy;
  for (final (name, asset) in [
    ('full', full),
    ('fixed', fixed),
    if (chunks.chunks.isNotEmpty) ('fastcdc', chunks),
    if (scanned.hasZstd) ('fastcdc-zstd', scanned),
  ]) {
    final release = describe(asset);
    final manifest = release.signedManifestBytes;
    if (manifest > Release.maxManifestBytes) continue;
    final estimate = await asset.estimateTransfer(
      reuseFrom: seed,
      useZstd: asset.hasZstd,
    );
    final cost = estimate.bytes + estimate.requests * requestCost + manifest;
    plans[name] = {
      'bodyBytes': estimate.bytes,
      'requests': estimate.requests,
      'manifestBytes': manifest,
      'comparisonCost': cost,
    };
    if (best == null || cost < best) {
      best = cost;
      strategy = name;
      winner = (asset: asset, estimate: estimate);
    }
  }
  if (best == null) throw const FormatException('Manifest too large');
  if (scanned.hasZstd && !winner.asset.hasZstd) {
    await File('${installer.path}.zst').delete();
  }
  stderr.writeln(
    jsonEncode({
      'installerMap': strategy,
      'requestCostBytes': requestCost,
      'plans': plans,
    }),
  );
  return winner;
}
