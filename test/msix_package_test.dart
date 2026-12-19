// Exercise Windows metadata parsing even on macOS and Linux.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/msix_package.dart';

void main() {
  String wire({
    String name = 'Example.Fixture',
    String publisher = 'CN=São Paulo, O=Exemplo',
    String version = '2.1.0.65535',
    String architecture = 'x64',
  }) => [
    name,
    publisher,
    version,
    architecture,
  ].map((v) => base64Encode(utf8.encode(v))).join(':');

  test('preserve version and publisher across Windows console encodings', () {
    expect(parseMsixIdentity(wire()), (
      name: 'Example.Fixture',
      publisher: 'CN=São Paulo, O=Exemplo',
      version: '2.1.0.65535',
      architecture: 'x64',
    ));
  });
  test('refuse ambiguous or unsupported MSIX identities', () {
    for (final bad in [
      wire(name: 'wrong/name'),
      wire(version: '1.0.0'),
      wire(version: '2.1.65536.0'),
      wire(version: '2.3.-1.0'),
      wire(architecture: ''),
      wire(architecture: 'amd64'),
      wire(publisher: 'a\nb'),
      wire(publisher: ' '),
      wire(publisher: 'x' * 4096),
      'a:b:c:d',
      '${wire()}:',
      '${wire()}${wire()}',
    ]) {
      expect(parseMsixIdentity(bad), isNull);
    }
  });
}
