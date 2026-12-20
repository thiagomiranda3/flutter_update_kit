// No WinSparkle installation required. Exercise the appcast and UI boundary.
import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/setup.dart';
import 'package:flutter_update_kit/winsparkle.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final feed = Uri.https('publisher.invalid', '/appcast.xml');
  final payload = utf8.encode('signed installer');

  test(
    'a signed appcast requires current consent and native verification',
    () async {
      final key = await Ed25519().newKeyPair();
      final signature = await Ed25519().sign(payload, keyPair: key);
      final xml =
          '<enclosure sparkle:version="2.0.0" '
          'sparkle:edSignature="${base64Encode(signature.bytes)}"/>';
      var body = xml;
      var reviews = 0, requests = 0;
      var cancel = true;
      var damage = false;
      var manual = true;
      final client = MockClient((req) async {
        expect(req.url, feed);
        expect(req.headers.containsKey('authorization'), isFalse);
        expect(req.followRedirects, isFalse);
        requests++;
        return http.Response(body, 200);
      });
      addTearDown(client.close);
      WinSparkleDriver open() => WinSparkleDriver(
        appcast: feed,
        client: client,
        manualMode: () => manual,
        previewVersion: (data) => data == xml ? '2.0.0' : null,
        review: (url) async {
          expect(url, feed);
          reviews++;
          if (cancel) return false;
          if (!await Ed25519().verify(
            damage ? [42] : payload,
            signature: signature,
          )) {
            throw const FormatException('Rejected signature');
          }
          return true;
        },
      );
      final session = FlutterUpdateKit.setup(
        version: '1.0.0',
        checkOnStart: false,
        updates: PlatformUpdates.withDriver(open()),
      );
      addTearDown(session.dispose);
      expect(open, throwsStateError);
      final old = (await session.check())!;
      final offer = (await session.check())!;
      expect(session.supportsStaging, isFalse);
      expect(reviews, 0);
      await expectLater(session.apply(expected: old), throwsStateError);
      await expectLater(
        session.apply(expected: offer, immediate: true),
        throwsStateError,
      );
      manual = false;
      await expectLater(session.apply(expected: offer), throwsStateError);
      expect(requests, 2);
      manual = true;
      body = '$xml ';
      await expectLater(session.apply(expected: offer), throwsStateError);
      expect(reviews, 0);
      body = xml;
      final fresh = (await session.check())!;
      expect(await session.apply(expected: fresh), isFalse);
      cancel = false;
      damage = true;
      await expectLater(session.apply(expected: fresh), throwsFormatException);
      expect(session.status.pendingRestart, isNull);
      damage = false;
      final approved = session.apply(expected: fresh);
      expect(session.apply(expected: fresh), same(approved));
      expect(await approved, isTrue);
      expect(reviews, 3);
      expect(session.available, isNull);
      await session.close();
      open().dispose();
    },
  );

  test(
    'no native scheduler, private URL, redirect, oversized or DTD appcast',
    () async {
      var manual = false;
      var status = 302;
      var body = 'redirect';
      final client = MockClient((_) async => http.Response(body, status));
      addTearDown(client.close);
      WinSparkleDriver open(Uri url) => WinSparkleDriver(
        appcast: url,
        client: client,
        manualMode: () => manual,
        previewVersion: (_) => fail('Unexpected preview'),
        review: (_) async => fail('Unexpected native review'),
      );
      for (final url in [
        feed.replace(query: 'token=private'),
        feed.replace(scheme: 'http'),
        feed.replace(userInfo: 'user'),
        feed.replace(fragment: 'selection'),
      ]) {
        expect(() => open(url), throwsArgumentError);
      }
      final driver = open(feed);
      addTearDown(driver.dispose);
      await expectLater(driver.check(), throwsStateError);
      manual = true;
      await expectLater(driver.check(), throwsFormatException);
      status = 200;
      for (final invalid in [
        'x' * 262145,
        '<!DOCTYPE rss>',
        '<!ENTITY a "hi">',
      ]) {
        body = invalid;
        await expectLater(driver.check(), throwsFormatException);
      }
    },
  );

  test(
    'dispose cancels a stalled preview and fences an active native dialog',
    () async {
      final pending = Completer<http.Response>();
      final client = MockClient((_) => pending.future);
      addTearDown(client.close);
      final shown = Completer<void>();
      final review = Completer<bool>();
      WinSparkleDriver open() => WinSparkleDriver(
        appcast: feed,
        client: client,
        manualMode: () => true,
        previewVersion: (xml) => '2',
        review: (_) {
          shown.complete();
          return review.future;
        },
      );
      final first = open();
      final checking = expectLater(first.check(), throwsStateError);
      first.dispose();
      await checking;
      pending.complete(http.Response('xml', 200));
      final next = open();
      final offer = (await next.check())!;
      final operation = next.apply(offer, immediate: false);
      await shown.future;
      next.dispose();
      expect(open, throwsStateError);
      review.complete(false);
      expect(await operation, isFalse);
      open().dispose();
    },
  );
}
