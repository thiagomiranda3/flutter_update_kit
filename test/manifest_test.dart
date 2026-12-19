// Exercise malformed feeds and valid signatures over invalid field layouts.
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

void main() {
  late SimpleKeyPair key;
  late SimplePublicKey public;
  final hash = 'a' * 64;
  final artifact = {'name': 'client.AppImage', 'size': 8, 'sha256': hash};
  final fields = <String, Object>{
    'app': 'sample',
    'channel': 'stable',
    'version': '1.0.1',
    'target': 'linux-x64',
    'notes': '',
    'rollout': 100,
    'installer': artifact,
    'sparkle': false,
  };

  setUpAll(() async {
    key = await Ed25519().newKeyPair();
    public = await key.extractPublicKey();
  });

  Future<Release> verify(Object? body) async {
    final bytes = utf8.encode(jsonEncode(body));
    final sig = await Ed25519().sign([
      ...utf8.encode('flutter_update_kit/v1\x00'),
      ...bytes,
    ], keyPair: key);
    return Release.verify(
      jsonEncode({
        'data': base64Encode(bytes),
        'signature': base64Encode(sig.bytes),
      }),
      public,
    );
  }

  test(
    'malformed envelopes give a format error without exposing response text',
    () async {
      for (final text in [
        'not-json-private',
        'null',
        '[]',
        '{}',
        '{"data":12,"signature":"private"}',
        '{"data":"private","signature":[]}',
        '{"data":"#private","signature":"?"}',
      ]) {
        await expectLater(
          Release.verify(text, public),
          throwsA(
            isA<FormatException>().having(
              (e) => e.toString(),
              'message',
              isNot(contains('private')),
            ),
          ),
          reason: text,
        );
      }
    },
  );

  test('rejects ill-typed signed release and transfer fields', () async {
    for (final body in <Object?>[
      null,
      [],
      {},
      {...fields, 'abi': false},
      {...fields, 'sequence': '1'},
      {...fields, 'mandatoryAfter': 0},
      {
        ...fields,
        'revoked': [{}],
      },
      {...fields, 'installer': []},
      for (final change in <Map<String, Object>>[
        {'size': 8.0},
        {
          'blocks': [42],
        },
        {'fastcdc1': {}},
        for (final row in <Object?>[
          null,
          42,
          {},
          [8],
          [8, hash, 2],
          [8, hash, null, null],
          [8, hash, 2, hash, 0],
        ])
          {
            'fastcdc1': [row],
          },
      ])
        {
          ...fields,
          'installer': {...artifact, ...change},
        },
    ]) {
      await expectLater(verify(body), throwsFormatException, reason: '$body');
    }
  });

  test('preserves defaults, unknown fields, and both range formats', () async {
    for (final row in [
      [8, hash],
      [8, hash, 3, hash],
    ]) {
      final result = await verify({
        ...fields,
        'futureFeature': true,
        'installer': {
          ...artifact,
          'fastcdc1': [row],
        },
      });
      expect(result.sequence, 0);
      expect(result.mandatory, isFalse);
      expect(result.revoked, isEmpty);
      expect(result.installer!.chunks.single.toJson(), row);
    }
  });
}
