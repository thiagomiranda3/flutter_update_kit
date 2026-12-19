// Publisher format, compatibility gate and detached signature.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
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

  List<int> randomBytes() {
    final rng = Random(42);
    return List.generate(32768, (_) => rng.nextInt(256));
  }

  List<(List<int>, int)> variants(List<int> old) => [
    ([...old.take(1024), 1, 2, 3, ...old.skip(1024)], 1),
    ([...old.take(1024), ...old.skip(1031)], 1),
    (List.filled(old.length, 0), 2),
    ([...old.skip(8192), ...old.take(8192)], 3),
    (
      [...old.take(4096), 19, ...old.getRange(4096, 24575), ...old.skip(24576)],
      3,
    ),
    ([...old.take(45), old[45] ^ 5, ...old.skip(46)], 0),
  ];
  Future<Uint8List> adaptive() => buildMacAotPatch(
    installed: base,
    updated: next,
    sequence: 7,
    signer: key,
    adaptive: true,
  );
  test(
    'adaptive publisher signs the format and saves bytes on shifted code',
    () async {
      final old = randomBytes();
      file(base, binary).writeAsBytesSync(old);
      for (final (bytes, kind) in variants(old)) {
        file(next, binary).writeAsBytesSync(bytes);
        final patch = await adaptive();
        final legacy = await build();
        expect(patch.length, lessThanOrEqualTo(legacy.length));
        if (kind == 0) {
          expect(patch, legacy);
          continue;
        }
        expect(ascii.decode(patch.take(8).toList()), 'FUKAOT02');
        expect(ByteData.sublistView(patch).getUint32(184), kind);
        expect(patch.length, lessThan(512));
        final signature = Signature(
          patch.sublist(192, 256),
          publicKey: await key.extractPublicKey(),
        );
        expect(
          await Ed25519().verify(patch.sublist(0, 192), signature: signature),
          isTrue,
        );
        patch[191] ^= 1;
        expect(
          await Ed25519().verify(patch.sublist(0, 192), signature: signature),
          isFalse,
        );
      }
    },
  );
  if (Platform.isMacOS) {
    test('Swift validates the Dart patch, base and offline receipt', () async {
      // Exercise a whole number of hash chunks and a short final read.
      for (final app in [base, next]) {
        file(app, 'MacOS/runner').writeAsBytesSync(Uint8List(256 * 1024));
        file(
          app,
          'Frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS',
        ).writeAsBytesSync(Uint8List(512 * 1024 + 3));
      }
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
        'macos/flutter_update_kit/Sources/flutter_update_kit/AOTLedger.swift',
        'test/aot_decoder.swift',
        '-o',
        '$root/decoder',
      ]);
      expect(compiler.exitCode, 0, reason: compiler.stderr.toString());
      Future<void> decode(List<int> target) async {
        File('$root/expected').writeAsBytesSync(target);
        final result = await Process.run('$root/decoder', [root]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }

      await decode(utf8.encode('longer replacement'));
      final tool = await Process.run('/usr/bin/swiftc', [
        '-O',
        '-target',
        '$arch-apple-macosx12.0',
        'macos/flutter_update_kit/Sources/flutter_update_kit/AOTPatch.swift',
        'tool/measure_receipt.swift',
        '-o',
        '$root/measure',
      ]);
      expect(tool.exitCode, 0, reason: tool.stderr.toString());
      final public = base64Encode(File('$root/key').readAsBytesSync());
      Future<ProcessResult> measure(String input, [String? output]) =>
          Process.run('$root/measure', [
            base.path,
            'runner',
            input,
            public,
            ?output,
          ]);
      final saved = File('$root/receipt');
      final prepare = await measure('$root/patch', saved.path);
      expect(prepare.exitCode, 0, reason: prepare.stderr.toString());
      final preparation = jsonDecode(prepare.stdout);
      expect(preparation['imageBytes'], 'longer replacement'.length);
      expect(preparation['stageMicroseconds'], isPositive);
      expect(preparation['peakProcessRssBytes'], isPositive);
      expect((await measure('$root/patch', saved.path)).exitCode, 1);
      final measured = await measure(saved.path);
      expect(measured.exitCode, 0, reason: measured.stderr.toString());
      final report = jsonDecode(measured.stdout);
      expect(report['imageBytes'], 'longer replacement'.length);
      expect(report['sequence'], 7);
      expect(report['peakProcessRssBytes'], greaterThan(0));
      await saved.writeAsBytes([0], mode: FileMode.append);
      expect((await measure(saved.path)).exitCode, 1);
      final old = randomBytes();
      file(base, binary).writeAsBytesSync(old);
      for (final (bytes, _) in variants(old)) {
        file(next, binary).writeAsBytesSync(bytes);
        final patch = await adaptive();
        File('$root/patch').writeAsBytesSync(patch);
        await decode(bytes);
      }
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
