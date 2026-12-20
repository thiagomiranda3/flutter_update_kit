// Reopen display history without preserving credentials, offers or consent.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/setup.dart';

class _Driver extends PlatformDriver {
  bool offline = false;

  @override
  Future<PlatformOffer?> check() async {
    if (offline) throw StateError('private token');
    return const PlatformOffer(
      'private build',
      notes: 'private url',
      phase: 'ready',
    );
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async =>
      true;
}

PlatformUpdates _open(_Driver driver, CheckHistory history) =>
    FlutterUpdateKit.setup(
      version: '1',
      updates: PlatformUpdates.withDriver(driver),
      history: history,
      checkOnStart: false,
    );

void main() {
  test(
    'malformed schedule hints are ignored and old histories stay display-only',
    () {
      final now = DateTime.now().millisecondsSinceEpoch;
      CheckHistory read(Map<String, Object?> extra) => CheckHistory(
        resumeSchedule: true,
        save: (_) async {},
        initial: jsonEncode({
          'schema': 2,
          'attempt': now,
          'success': now,
          'current': true,
          'retryAt': null,
          ...extra,
        }),
      );
      for (final invalid in [
        {'current': 1},
        {'success': now - 20},
        {'success': null},
        {'retryAt': now + 20},
        {
          'current': false,
          'retryAt': now + const Duration(days: 2).inMilliseconds,
        },
        {'current': false, 'retryAt': 'private'},
        {'token': 'private'},
      ]) {
        final history = read(invalid);
        expect(history.resumeFrom, isNull);
        expect(history.retryAt, isNull);
        expect(history.lastAttempt, isNull);
      }
      final legacy = CheckHistory(
        resumeSchedule: true,
        save: (_) async {},
        initial: '{"schema":1,"attempt":0,"success":1}',
      );
      expect(legacy.lastSuccess!.millisecondsSinceEpoch, 1);
      expect(legacy.resumeFrom, isNull);
    },
  );

  test('restart restores timestamps alone after a failed refresh', () async {
    final root = await Directory.systemTemp.createTemp('kit-history');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/history');
    Future<void> save(String data) async {
      await file.writeAsString(data, flush: true);
    }

    final driver = _Driver();
    final session = _open(driver, CheckHistory(save: save));
    await session.check();
    final success = session.status.lastSuccess!;
    expect(session.status.pendingRestart, isTrue);
    driver.offline = true;
    await expectLater(session.check(), throwsStateError);
    final attempt = session.status.lastAttempt!;
    await session.close();
    final text = await file.readAsString();
    expect(jsonDecode(text), {
      'schema': 1,
      'attempt': attempt.millisecondsSinceEpoch,
      'success': success.millisecondsSinceEpoch,
    });
    final next = _open(_Driver(), CheckHistory(initial: text, save: save));
    addTearDown(next.close);
    expect(
      next.status.lastSuccess?.millisecondsSinceEpoch,
      success.millisecondsSinceEpoch,
    );
    expect(
      next.status.lastAttempt?.millisecondsSinceEpoch,
      attempt.millisecondsSinceEpoch,
    );
    expect(next.status.error, isNull);
    expect(next.status.pendingRestart, isNull);
    expect(next.available, isNull);
    await expectLater(next.apply(), throwsStateError);
  });

  test(
    'slow preferences coalesce and close drains a failed then successful write',
    () async {
      final gate = Completer<void>();
      final writes = <String>[];
      final history = CheckHistory(
        save: (data) async {
          writes.add(data);
          if (writes.length == 1) {
            await gate.future;
            throw StateError('storage unavailable');
          }
        },
      );
      final session = _open(_Driver(), history);
      for (var i = 0; i < 5; i++) {
        await session.check();
      }
      expect(writes, hasLength(1));
      var closed = false;
      final drain = session.close().then((_) {
        closed = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse);
      gate.complete();
      await drain;
      expect(writes, hasLength(2));
      expect(history.writeError, isNull);
      expect(
        jsonDecode(writes.last)['attempt'],
        session.status.lastAttempt!.millisecondsSinceEpoch,
      );
    },
  );

  test(
    'invalid preferences and write failures do not change the update result',
    () async {
      for (final initial in [
        '{',
        'null',
        '[]',
        'x' * 257,
        '{"schema":1,"attempt":0,"success":true}',
        '{"schema":1,"attempt":0,"success":null,"offer":"2"}',
        '{"schema":1,"attempt":999999999999999,"success":0}',
        '{"schema":2,"attempt":0,"success":0}',
      ]) {
        final history = CheckHistory(
          initial: initial,
          save: (_) async => throw StateError('storage unavailable'),
        );
        final session = _open(_Driver(), history);
        expect(session.status.lastAttempt, isNull);
        expect(await session.check(), isNotNull);
        await history.flush();
        expect(session.status.error, isNull);
        expect(history.writeError, isA<StateError>());
        await session.close();
      }
    },
  );
}
