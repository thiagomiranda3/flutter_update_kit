// Reconstruct a real Flutter release, verify its seal and wait for one frame.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/preflight.dart';
import 'package:flutter_update_kit/runner_patch.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:path/path.dart' as p;

import '../../tool/https_fixture.dart';

// Only copy from the two trusted build outputs on a disposable runner.
// Keep the external launcher's files independent of both signed app trees.
Future<Directory> copyBuild(Directory source, Directory output) async {
  await output.create();
  await for (final item in source.list(recursive: true, followLinks: false)) {
    final path = p.join(output.path, p.relative(item.path, from: source.path));
    if (item is Directory) {
      await Directory(path).create(recursive: true);
    } else if (item is File) {
      await File(path).parent.create(recursive: true);
      await item.copy(path);
    } else {
      throw StateError('Expected ordinary build files');
    }
  }
  return output;
}

Future<void> main(List<String> args) async {
  final getman = args.length == 1 && args.single == '--getman';
  if (args.isNotEmpty && !getman) throw ArgumentError('Unexpected probe');
  final staging = await Directory('build').absolute.createTemp('probe-');
  final originalBuild = Directory('build/probe-base').absolute;
  final base = getman
      ? await copyBuild(
          originalBuild,
          Directory(p.join(staging.path, 'Getman base')),
        )
      : originalBuild;
  final pin = Platform.environment['KIT_TEST_CERTIFICATE'];
  final next = Directory('build/probe-next').absolute;
  final target = Platform.operatingSystem;
  final binary = getman ? 'getman' : 'update_kit_example';
  final entry = Platform.isWindows ? '$binary.exe' : binary;
  final app = getman ? 'getman-pilot' : 'probe';
  final key = await Ed25519().newKeyPair();
  final signature = await signBundle(base, app, '1.0.0', entry, key);
  final patch = await buildRunnerPatch(
    installed: base,
    updated: next,
    target: target,
    app: app,
    entry: entry,
    current: '1.0.0',
    version: '2.0.0',
    signer: key,
    adaptive: true,
  );
  final profiles = MigrationProfiles(
    Directory(p.join(staging.path, 'profiles')),
    freeBytes: availableBytes,
    reserveBytes: 1024 * 1024,
  );
  final supervisor = BundleSupervisor(
    profiles: profiles,
    platformCheck: getman && Platform.isWindows && pin != null
        ? (slot) =>
              windowsDistributionTrust(File(p.join(slot.root.path, entry)), pin)
        : null,
    app: app,
    entry: entry,
    journal: File(p.join(staging.path, 'journal.json')),
    key: await key.extractPublicKey(),
  );
  // The installer fixture is deliberately inert. It exercises verification
  // and discard only. The real application below runs from the signed slot.
  final fallback = Uint8List(patch.length + 1);
  final name = Platform.isWindows ? 'full.exe' : 'full.AppImage';
  final signer = await Ed25519().newKeyPair();
  final release = Release(
    app: app,
    target: '$target-x64',
    channel: 'stable',
    abi: 'probe-v1',
    version: '2.0.0',
    baseline: '1.0.0',
    sequence: 1,
    installer: Artifact(
      name,
      fallback.length,
      sha256.convert(fallback).toString(),
    ),
    aot: Artifact('code.aot', patch.length, sha256.convert(patch).toString()),
  );
  final wire = await release.sign(signer);
  var missing = true;
  var feedRequests = 0;
  var patchRequests = 0;
  var nativeRequests = 0;
  final site = await staging.createTemp('site-');
  await File(p.join(site.path, 'update.json')).writeAsString(wire);
  await File(p.join(site.path, 'code.aot')).writeAsBytes(patch);
  await File(p.join(site.path, name)).writeAsBytes(fallback);
  final host = await HttpsFixture.start(
    site,
    beforeResponse: (request) async {
      final path = request.uri.pathSegments.last;
      if (path == 'update.json') {
        feedRequests++;
      } else if (path == 'code.aot') {
        patchRequests++;
        if (missing) return 404;
      } else if (path == name) {
        nativeRequests++;
      } else {
        return 404;
      }
      return null;
    },
  );
  final transport = host.client();
  final kit = UpdateKit(
    app: app,
    target: release.target,
    channel: release.channel,
    abi: release.abi!,
    current: '1.0.0',
    publicKey: base64Encode((await signer.extractPublicKey()).bytes),
    storage: staging,
    feed: host.feed,
    freeBytes: availableBytes,
    client: transport,
    recheckAot: true,
  );
  late final BundleSlot staged;
  try {
    final offer = (await kit.check())!;
    Future<AotDelivery> deliver() => kit.stageAotOrFallback(
      offer,
      runningVersion: '1.0.0',
      approveFallback: (native, reason) async =>
          missing &&
          reason == AotFallbackReason.unavailable &&
          native.release.installer?.name == name,
      stage: (bytes) async {
        staged = await stageRunnerPatch(
          supervisor: supervisor,
          base: BundleSlot(base, '1.0.0', signature),
          staging: staging,
          target: target,
          version: offer.release.version,
          patch: bytes,
          reuseStaged: true,
          freeBytes: availableBytes,
        );
      },
    );
    if (await deliver() != AotDelivery.installerStaged) {
      throw StateError('Missing fallback installation');
    }
    await kit.discardStaged((await kit.pendingInstaller())!);
    missing = false;
    if (await deliver() != AotDelivery.patchStaged ||
        kit.lastEvent?.update?.stagedAot != true ||
        await kit.pendingInstaller() != null ||
        feedRequests != 6 ||
        patchRequests != 2 ||
        nativeRequests != 1) {
      throw StateError('Unexpected code or installer transfer');
    }
    stdout.writeln(
      '$target verified the signed fallback and independent runner key',
    );
  } finally {
    kit.dispose();
    transport.close();
    await host.close();
  }
  final retry = await stageRunnerPatch(
    supervisor: supervisor,
    base: BundleSlot(base, '1.0.0', signature),
    staging: staging,
    target: target,
    version: '2.0.0',
    patch: patch,
    reuseStaged: true,
    freeBytes: (_) async => 0,
  );
  if (!p.equals(retry.root.path, staged.root.path)) {
    throw StateError('Retry created a duplicate runner');
  }
  stdout.writeln('$target verified the reusable runner without another copy');
  await profiles.original.create(recursive: true);
  final original = await File(p.join(profiles.original.path, 'request'))
      .writeAsString('draft', flush: true);
  final installed = BundleSlot(base, '1.0.0', signature);
  Future<void> render(
    BundleSlot slot, [
    String? action,
    Directory? profile,
  ]) async {
    await supervisor.verifySlot(slot);
    final process = await Process.start(
      p.join(slot.root.path, entry),
      const [],
      workingDirectory: slot.root.path,
      environment: {
        'KIT_PROFILE_ACTION': ?action,
        'UPDATE_PROFILE': ?profile?.path,
      },
      mode: ProcessStartMode.inheritStdio,
    );
    final result = await process.exitCode.timeout(
      const Duration(seconds: 45),
      onTimeout: () {
        process.kill();
        throw StateError('Runner did not render a frame');
      },
    );
    if (result != 42) throw StateError('Unexpected runner exit $result');
  }

  if (getman) {
    await render(installed, 'seed', profiles.original);
  } else {
    await render(staged);
  }
  final external = getman && (Platform.isLinux || pin != null);
  final config = File(p.join(staging.path, 'launcher.json'));
  final launcherBundle = Directory(p.join(staging.path, 'Getman launcher'));
  final launcher = p.join(
    launcherBundle.path,
    'bin',
    Platform.isWindows ? 'launch.exe' : 'launch',
  );
  if (getman) {
    await copyBuild(
      Directory('build/launcher/bundle').absolute,
      launcherBundle,
    );
    if (Platform.isWindows &&
        pin != null &&
        !await windowsDistributionTrust(File(launcher), pin)) {
      throw StateError('Getman launcher identity mismatch');
    }
    Map<String, String> slot(BundleSlot value) => {
      'directory': value.root.absolute.path,
      'version': value.version,
      'signature': value.signature,
    };
    await config.writeAsString(
      jsonEncode({
        'app': app,
        'entry': entry,
        'publicKey': base64Encode((await key.extractPublicKey()).bytes),
        'certificate': pin ?? '0' * 40,
        'journal': supervisor.journal.path,
        'profiles': profiles.root.path,
        'base': slot(installed),
        'candidate': slot(staged),
      }),
    );
    if (!external) {
      final denied = await Process.run(launcher, [config.path]);
      if (denied.exitCode != 78 || await supervisor.journal.exists()) {
        throw StateError('Expected platform trust refusal');
      }
      stdout.writeln(
        'External launcher refused untrusted Getman runner. '
        'Remaining tests use the in-process supervisor.',
      );
    }
  }
  Future<LaunchResult> launch(String action) async {
    final env = {'KIT_PROFILE_ACTION': action};
    if (!external) return supervisor.run(installed, staged, environment: env);
    final result = await Process.run(launcher, [
      config.path,
    ], environment: env).timeout(const Duration(seconds: 120));
    if (result.exitCode != 0) {
      throw StateError('Launcher failed: ${result.stderr}');
    }
    final report = await supervisor.inspectInstallations(installed, staged);
    if (report.selected != JournalSelection.base &&
        report.selected != JournalSelection.candidate) {
      throw StateError('Missing launcher selection');
    }
    final rollback = report.selected == JournalSelection.base;
    stdout.writeln(
      'External Getman launcher selected ${report.selected.name} after $action',
    );
    return (
      version: rollback ? installed.version : staged.version,
      rolledBack: rollback,
      exitCode: result.exitCode,
    );
  }

  final accepted = await launch('migrate');
  if (accepted.rolledBack ||
      accepted.exitCode != 0 ||
      accepted.version != '2.0.0') {
    throw StateError('Reconstructed Flutter runner did not confirm');
  }
  stdout.writeln(
    '$target rendered the reconstructed AOT, ${patch.length} patch bytes',
  );
  final journal = jsonDecode(await supervisor.journal.readAsString());
  final saved = File(p.join(profiles.root.path, journal['profile'], 'request'));
  if (await saved.readAsString() != 'draft-v2' ||
      await original.readAsString() != 'draft') {
    throw StateError('Incorrect profile selection after migration');
  }
  Future<void> checkProfiles(
    ProfileRole originalRole,
    ProfileRole trialRole,
  ) async {
    final inventory = await supervisor.listProfiles();
    if (inventory.length != 2 ||
        inventory.first.name != 'original' ||
        inventory.first.role != originalRole ||
        inventory.last.name != journal['profile'] ||
        inventory.last.role != trialRole ||
        inventory.any((item) => item.bytes <= 0)) {
      throw StateError('Unexpected profile inventory for $target');
    }
  }

  await checkProfiles(ProfileRole.previous, ProfileRole.active);
  final preview = await supervisor.previewRollback(installed, staged);
  if (!preview.restoresProfile || preview.rollbackVersion != '1.0.0') {
    throw StateError('Missing signed recovery target');
  }
  final restored = await launch('fail');
  final recovered = File(p.join(profiles.original.path, 'recovered'));
  if (!restored.rolledBack ||
      restored.version != '1.0.0' ||
      restored.exitCode != 0 ||
      await recovered.readAsString() != '1.0.0' ||
      await original.readAsString() != 'draft' ||
      await saved.readAsString() != 'new-edit') {
    throw StateError('Flutter recovery lost the original or newer edit');
  }
  await checkProfiles(ProfileRole.active, ProfileRole.retained);
  if (getman) {
    await render(staged, 'inspect', saved.parent);
    if (external) {
      // Both copies become unusable. Recovery must keep the previously
      // selected version, both profiles and the rejection decision.
      final before = await supervisor.journal.readAsString();
      for (final slot in [installed, staged]) {
        await File(p.join(slot.root.path, 'extra-file'))
            .create(exclusive: true);
      }
      final denied = await Process.run(launcher, [config.path]);
      if (denied.exitCode != 78) throw StateError('Launched a damaged release');
      final report = await supervisor.inspectInstallations(installed, staged);
      if (report.base != SlotIntegrity.invalid ||
          report.candidate != SlotIntegrity.invalid) {
        throw StateError('Both damaged trees must be reported');
      }
      final prepared = await copyBuild(
        originalBuild,
        Directory(p.join(staging.path, 'repair')),
      );
      final retained = await supervisor.restoreSelectedInstallation(
        installed,
        staged,
        expected: report,
        replacement: prepared,
      );
      if (retained == null ||
          !await File(p.join(retained.path, 'extra-file')).exists() ||
          await supervisor.journal.readAsString() != before) {
        throw StateError(
          'Recovery changed the selection or lost the damaged files',
        );
      }
      await recovered.delete();
      final restarted = await launch('fail');
      if (restarted.version != '1.0.0' ||
          await recovered.readAsString() != '1.0.0' ||
          await original.readAsString() != 'draft' ||
          await saved.readAsString() != 'new-edit') {
        throw StateError(
          'Getman did not recover the original and edited profiles',
        );
      }
      stdout.writeln(
        'Getman repaired both-slot outage, launched selected base and retained edits',
      );
    }
    stdout.writeln(
      '$target restored Getman and verified both saved requests and drafts',
    );
  }
  stdout.writeln(
    '$target confirmed Flutter migration, recovered after exit 17 and retained both profiles',
  );
}
