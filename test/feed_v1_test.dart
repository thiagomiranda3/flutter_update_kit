// Interoperate with an independent publisher's exact wire fixtures.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../tool/compatibility/feed.dart' as corpus;

void main() {
  const fixture = 'test/fixtures/feed-v1.json';
  test('published v1 examples have the expected decoder outcomes', () async {
    await corpus.main([fixture, 'current']);
  });

  test('withdrawal and exact policy bytes survive restart', () async {
    final data = jsonDecode(await File(fixture).readAsString());
    final root = await Directory.systemTemp.createTemp('feed-policy-');
    addTearDown(() => root.delete(recursive: true));
    final items = <String, String>{
      for (final item in data['cases']) item['name']: item['wire'],
    };
    Future<Update?> check(String name, {bool rewrap = false}) async {
      final wire = items[name]!;
      final updater = UpdateKit(
        app: 'demo',
        channel: 'stable',
        target: 'linux-x64',
        abi: 'v1',
        current: '1.0.0',
        storage: root,
        publicKey: data['publicKey'],
        feed: Uri.https('example.invalid', '/update.json'),
        client: MockClient((request) async {
          expect(request.url.path, '/update.json');
          return http.Response(rewrap ? '$wire\n' : wire, 200);
        }),
      );
      try {
        return await updater.check();
      } finally {
        await updater.close();
      }
    }

    expect((await check('optional'))?.release.sequence, 3);
    expect((await check('optional'))?.release.notes, 'revisão ✓');
    await expectLater(check('optional', rewrap: true), throwsFormatException);
    await expectLater(check('unknown-required'), throwsFormatException);
    expect((await check('fixed-block'))?.release.sequence, 4);
    expect(await check('withdrawal'), isNull);
    await expectLater(check('fixed-block'), throwsFormatException);
    await expectLater(check('legacy'), throwsFormatException);
  });
}
