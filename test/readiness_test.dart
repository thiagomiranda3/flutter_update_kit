// The launcher accepts only a full ticket on its own line.
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/readiness.dart';

void main() {
  const line = 'UPDATE_READY a-B_9';
  test('every split, including CRLF across reads and native noise', () {
    for (final end in ['\r', '\n', '\r\n', '']) {
      final data = [255, 0, 10, ...'$line$end'.codeUnits];
      for (var split = 0; split <= data.length; split++) {
        final input = ReadinessLine('a-B_9');
        expect(
          input.add(data.sublist(0, split)) ||
              input.add(data.sublist(split)) ||
              input.atEnd,
          isTrue,
        );
      }
    }
  });
  test('bad lines cannot be resynchronized until a delimiter', () {
    final input = ReadinessLine('a-B_9');
    for (final bad in [
      'x$line',
      '${line}z',
      ' $line',
      '$line ',
      'UPDATE_READY a-B_',
    ]) {
      for (final byte in '$bad\n'.codeUnits) {
        expect(input.add([byte]), isFalse);
      }
      expect(input.atEnd, isFalse);
    }
    expect(input.add(line.codeUnits), isFalse);
    expect(input.add([255]), isFalse);
    expect(input.atEnd, isFalse);
    expect(input.add('\r\n$line\n'.codeUnits), isTrue);
  });
}
