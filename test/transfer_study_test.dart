// Distinguish a publisher's single uploaded map from per-client traffic.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/transfer_study.dart';

void main() {
  final rows = [
    for (final from in [1, 2])
      for (final method in ['full', 'fixed', 'fastcdc'])
        <String, Object>{
          'from': from,
          'to': 3,
          'case': method,
          'assembledBytes': 1000000,
          'manifestBytes': 500,
          'predictedBytes': switch (method) {
            'full' => 1000000,
            'fixed' => 500000,
            _ => from == 1 ? 450000 : 400000,
          },
          'predictedRequests': method == 'fastcdc' ? 12 : 1,
        },
  ];
  test('forecast selects one upload and includes the manifest recheck', () {
    final result = forecast(rows, {
      'mode': 'size',
      'v1': 2,
      'v2': 3,
      'per1000Requests': 1,
      'egressPerGiB': 2,
      'storagePerGiB': 5,
    });
    expect(result['selected'], 'fastcdc');
    final fast = (result['candidates'] as List<Row>).last;
    expect(fast['uploadBytes'], 1000500);
    expect(fast['payloadBytes'], 2100000);
    expect(fast['metadataBytes'], 5000);
    expect(fast['requests'], 70);
    expect(
      fast['estimatedCost'],
      closeTo(0.07 + (2105000 * 2 + 1000500 * 5) / (1 << 30), 1e-10),
    );
    expect(forecast(rows, {'mode': 'disabled'})['selected'], 'full');
    expect(forecast(rows, {'mode': 'speed'})['selected'], 'fixed');
    expect(forecast(rows, {})['selected'], 'fixed');
    expect(() => forecast(rows, {'v1': -1}), throwsFormatException);
    expect(() => forecast(rows, {'bytesPerSecond': 0}), throwsFormatException);
    expect(
      () => forecast(rows, {'per1000Requests': -0.001}),
      throwsFormatException,
    );
  });
  test('a local native pair is required together', () async {
    await expectLater(study({'nativeV1': 'old'}), throwsFormatException);
    await expectLater(study({'latencyMs': 7000}), throwsFormatException);
    await expectLater(study({'secret': 'never'}), throwsFormatException);
    await expectLater(
      study({'trustedMacArchives': 'local', 'reference': 'other'}),
      throwsFormatException,
    );
    await expectLater(study({'trustedMacArchives': ''}), throwsFormatException);
  });
  test(
    'measure signed requests, retries, warm reuse and failed second hop over TLS',
    () async {
      final report = await study({'latencyMs': 1});
      final transfers = report['transfers'] as List<Row>;
      expect(transfers, hasLength(24));
      for (final row in transfers) {
        switch (row['case']) {
          case 'retry':
            expect(row['requests'], (row['predictedRequests'] as int) + 1);
          case 'no-ranges':
            expect(row['rejected'], 1);
            expect(row['bodyBytes'], row['assembledBytes']);
          case 'warm':
            expect(row['reusedBytes'], greaterThan(0));
          case 'cold':
            expect(row['reusedBytes'], 0);
          default:
            expect(row['bodyBytes'], row['predictedBytes']);
        }
      }
      final plans = report['plans'] as List<Row>;
      expect(plans.first['optInUpload'], contains('candidate.aot'));
      expect(plans.last, isNot(contains('optInUpload')));
      expect((report['module'] as Row)['build'], 'logic');
      expect(report['chain'], hasLength(2));
      final lost = report['interruptedFinalHop'] as Row;
      expect(lost['bodyBytes'], lost['assembledBytes']);
      expect(lost['bodyBytes'], greaterThan(lost['predictedBytes'] as int));
    },
    skip: !Platform.isLinux && !Platform.isMacOS,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
