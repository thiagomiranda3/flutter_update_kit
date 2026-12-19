// Browser tests run on Chrome using Flutter's real browser runtime.
@TestOn('browser')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/web_driver.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'same-origin check compares numeric build numbers and reloads on consent',
    () async {
      var build = '9';
      var reloaded = false;
      final driver = BrowserUpdatePlugin(
        '1.0.0+9',
        Uri.base.resolve('/nested/'),
        () => reloaded = true,
        MockClient((request) async {
          expect(request.url.path, '/nested/version.json');
          expect(request.url.queryParameters.containsKey('check'), isTrue);
          return http.Response(
            jsonEncode({'version': '1.0.0', 'build_number': build}),
            200,
          );
        }),
      );
      addTearDown(driver.dispose);
      expect(await driver.check(), isNull);
      build = '10';
      final offer = await driver.check();
      expect(offer?.version, '1.0.0+10');
      expect(reloaded, isFalse);
      build = '11';
      await expectLater(
        driver.apply(offer!, immediate: false),
        throwsStateError,
      );
      expect(reloaded, isFalse);
      build = '10';
      await driver.apply(offer, immediate: false);
      expect(reloaded, isTrue);
    },
  );
  test('foreign base rejected before any HTTP call', () async {
    final driver = BrowserUpdatePlugin(
      '1.0.0',
      Uri.parse('https://invalid.example/'),
      () {},
      MockClient((request) => fail('Unexpected cross-origin request')),
    );
    addTearDown(driver.dispose);
    await expectLater(driver.check(), throwsStateError);
  });
}
