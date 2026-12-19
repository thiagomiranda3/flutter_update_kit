// The local metadata helper must finish even when a reader stalls or floods.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/package_query.dart';

void main() {
  if (Platform.isWindows) return;
  test(
    'native metadata output must be bounded and exit successfully',
    () async {
      Future<List<int>?> echo(String value) =>
          queryPackage('/bin/echo', [value], environment: const {});
      expect(ascii.decode((await echo('a' * 4095))!).length, 4096);
      expect(await echo('a' * 4096), isNull);
      expect(
        await queryPackage('/no/such/kit/tool', [], environment: const {}),
        isNull,
      );
      expect(
        await queryPackage('/bin/cat', [
          '/no/such/kit/file',
        ], environment: const {}),
        isNull,
      );
    },
  );
  test('native metadata reader stops at its deadline', () async {
    final result = await queryPackage(
      '/bin/sleep',
      ['30'],
      environment: const {},
      timeout: const Duration(milliseconds: 100),
    ).timeout(const Duration(seconds: 5));
    expect(result, isNull);
  });
}
