// Both native metadata queries must produce one unambiguous package.
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/linux_package.dart';

void main() {
  test('native package versions preserve the epoch, release and CPU', () {
    expect(parsePackageIdentity('demo\t2:1.0~rc1-3\tamd64\n', rpm: false), (
      name: 'demo',
      version: '2:1.0~rc1-3',
      architecture: 'amd64',
    ));
    for (final epoch in ['0', '3']) {
      expect(
        parsePackageIdentity('demo\t1.0-3.fc41\tx86_64\t$epoch\n', rpm: true),
        (
          name: 'demo',
          version: epoch == '0' ? '1.0-3.fc41' : '3:1.0-3.fc41',
          architecture: 'x86_64',
        ),
      );
    }
  });
  test('reject missing, ambiguous, oversized and malformed package fields', () {
    for (final value in [
      'demo\t1.0\tall\ndemo\t1.1\tall\n',
      'demo\t1.0\tall',
      'demo\t\tall\n',
      '\t1.0\tall\n',
      'demo\t1.0\t(none)\n',
      'demo\t1.0\tall\r\n',
      'demo\t1.0\tx86_64\t-1\n',
      'demo\t1.0\tx86_64\t00\n',
      'demo\t1.0\tx86_64\tunknown\n',
      'demo\t1.0\tall\u0000\n',
      '${'a' * 4096}\t1.0\tall\n',
    ]) {
      for (final rpm in [false, true]) {
        expect(parsePackageIdentity(value, rpm: rpm), isNull);
      }
    }
  });
}
