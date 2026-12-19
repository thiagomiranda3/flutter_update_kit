// Publisher format, compatibility gate and detached signature.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/aot_patch.dart';

void main() {
  late Directory base, next;
  late KeyPair key;
  const binary = 'Frameworks/App.framework/Versions/A/App';
  File file(Directory app, String name) =>
      File('${app.path}/Contents/$name')..createSync(recursive: true);

  setUp(() async {
    final root = Directory.systemTemp.createTempSync();
    addTearDown(() => root.deleteSync(recursive: true));
    base = Directory('${root.path}/base');
    next = Directory('${root.path}/next');
    key = await Ed25519().newKeyPair();
    for (final app in [base, next]) {
      file(app, 'MacOS/runner').writeAsStringSync('host');
      file(
        app,
        'Frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS',
      ).writeAsStringSync('engine');
      file(app, binary).writeAsStringSync('original');
    }
  });

  Future<Uint8List> build([int sequence = 7]) => buildMacAotPatch(
    installed: base,
    updated: next,
    sequence: sequence,
    signer: key,
  );

  if (Platform.isMacOS) {
    test('Swift validates the Dart patch, base and offline receipt', () async {
      file(next, binary).writeAsStringSync('longer replacement');
      final root = base.parent.path;
      File('$root/patch').writeAsBytesSync(await build());
      File('$root/key').writeAsBytesSync(
        (await key.extractPublicKey() as SimplePublicKey).bytes,
      );
      final arch = (await Process.run('/usr/bin/uname', [
        '-m',
      ])).stdout.toString().trim();
      final compiler = await Process.run('/usr/bin/swiftc', [
        '-target',
        '$arch-apple-macosx12.0',
        'macos/flutter_update_kit/Sources/flutter_update_kit/AOTPatch.swift',
        'test/aot_decoder.swift',
        '-o',
        '$root/decoder',
      ]);
      expect(compiler.exitCode, 0, reason: compiler.stderr.toString());
      final result = await Process.run('$root/decoder', [root]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  for (final target in ['new', 'longer replacement']) {
    test('authenticated delta reconstructs $target', () async {
      file(next, binary).writeAsStringSync(target);
      final bytes = await build();
      final header = bytes.sublist(0, 184);
      final signature = Signature(
        bytes.sublist(184, 248),
        publicKey: await key.extractPublicKey(),
      );
      expect(await Ed25519().verify(header, signature: signature), isTrue);
      expect(ascii.decode(header.take(8).toList()), 'FUKAOT01');
      expect(ByteData.sublistView(header).getUint64(8), 7);
      expect(ByteData.sublistView(header).getUint64(16), target.length);
      final body = bytes.sublist(248);
      expect(sha256.convert(body).bytes, header.sublist(152));
      final delta = ZLibDecoder(raw: true).convert(body);
      final original = ascii.encode('original');
      for (var i = 0; i < original.length && i < delta.length; i++) {
        delta[i] ^= original[i];
      }
      expect(ascii.decode(delta), target);
      expect(sha256.convert(delta).bytes, header.sublist(120, 152));
      header[10] ^= 1;
      expect(await Ed25519().verify(header, signature: signature), isFalse);
    });
  }

  test('rejects replay sequence zero, empty changes and host drift', () async {
    await expectLater(build(0), throwsArgumentError);
    await expectLater(build(), throwsFormatException);
    file(next, binary).writeAsStringSync('new');
    file(next, 'MacOS/runner').writeAsStringSync('different');
    await expectLater(build(), throwsFormatException);
    file(next, 'MacOS/runner').writeAsStringSync('host');
    file(next, 'Resources/plugin').writeAsStringSync('added');
    await expectLater(build(), throwsFormatException);
  });
}
