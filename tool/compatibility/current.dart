// Only the current publisher can declare a code patch and a native fallback.
import 'dart:io';

import 'package:flutter_update_kit/flutter_update_kit.dart';

import 'preview.dart' as preview;

Future<void> main(List<String> args) => preview.run(
  args.single,
  native: (root) async {
    Future<Artifact> fixture(String name, int length) async =>
        Artifact.fromFile(
          await File('${root.path}/$name').writeAsBytes(List.filled(length, 1)),
        );
    return Release(
      app: 'interop',
      channel: 'stable',
      target: 'linux-x64',
      abi: 'v1',
      version: '1.4.0',
      sequence: 4,
      baseline: '1.0.0',
      installer: await fixture('demo.AppImage', 1024),
      aot: await fixture('revision.aot', 512),
    );
  },
);
