// Offline publisher. Measure the exact candidate before adding it to a feed.
/// Selects a code-only patch or falls back to the supplied native release.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/aot_patch.dart';
import 'package:flutter_update_kit/runner_patch.dart';
import 'package:pub_semver/pub_semver.dart';

/// A signed patch when applicable and the reason for the decision.
typedef AotPlan = ({Uint8List? patch, String reason});

/// Builds and signs a compatible patch for an unpacked desktop application.
/// Pass [nativeBytes] for the smallest available native delivery, including
/// any installer differential. Zero means every byte is available locally.
/// A tie prefers the ordinary native update.
/// The [signer] must be the dedicated runner key. The manifest key is separate.
/// Filesystem errors are fatal. Incompatible native changes use the fallback.
Future<AotPlan> planAot({
  required String target,
  required Directory installed,
  required Directory updated,
  required String app,
  required String current,
  required String version,
  required int sequence,
  required KeyPair signer,
  String? entry,
  bool adaptive = false,
  int? nativeBytes,
}) async {
  final os = target.split('-').first;
  final base = Version.parse(current);
  final next = Version.parse(version);
  if (!{'macos', 'linux', 'windows'}.contains(os) ||
      !target.startsWith('$os-') ||
      target.length <= os.length + 1 ||
      app.isEmpty ||
      sequence <= 0 ||
      base.build.isNotEmpty ||
      next.build.isNotEmpty ||
      next <= base ||
      (nativeBytes != null && nativeBytes < 0) ||
      (os != 'macos' && (entry == null || entry.isEmpty))) {
    throw ArgumentError('Invalid desktop AOT plan');
  }
  late Uint8List patch;
  try {
    patch = os == 'macos'
        ? await buildMacAotPatch(
            installed: installed,
            updated: updated,
            sequence: sequence,
            signer: signer,
            adaptive: adaptive,
          )
        : await buildRunnerPatch(
            installed: installed,
            updated: updated,
            target: os,
            adaptive: adaptive,
            app: app,
            entry: entry!,
            current: current,
            version: version,
            signer: signer,
          );
  } on FormatException catch (e) {
    return (patch: null, reason: e.message);
  }
  if (nativeBytes != null && patch.length >= nativeBytes) {
    return (
      patch: null,
      reason: 'Native delivery costs no more than the patch',
    );
  }
  return (patch: patch, reason: 'Compatible signed code image');
}
