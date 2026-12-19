// File-level checks for verified external launch without executing any slot.
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/supervisor.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'the signed inventory is checked after asynchronous platform policy',
    () async {
      final root = await Directory.systemTemp.createTemp('slot-');
      addTearDown(() => root.delete(recursive: true));
      final app = await root.createTemp();
      final entry = await File(p.join(app.path, 'app'))
          .writeAsString('original');
      final key = await Ed25519().newKeyPair();
      final slot = BundleSlot(
        app,
        '1.0.1',
        await signBundle(app, 'demo', '1.0.1', 'app', key),
      );
      var change = false;
      var allow = true;
      final supervisor = BundleSupervisor(
        app: 'demo',
        entry: 'app',
        key: await key.extractPublicKey(),
        journal: File(p.join(root.path, 'journal')),
        platformCheck: (slot) async {
          if (change) await entry.writeAsString('replaced');
          return allow;
        },
      );
      await supervisor.verifySlot(slot);
      allow = false;
      await expectLater(supervisor.verifySlot(slot), throwsFormatException);
      allow = true;
      change = true;
      await expectLater(supervisor.verifySlot(slot), throwsFormatException);
    },
  );
}
