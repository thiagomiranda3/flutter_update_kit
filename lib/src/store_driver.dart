// The stores own executable delivery. This adapter never loads remote code.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'platform_contract.dart';

/// Store adapter for Android Play or iOS App Store distribution.
class StoreDriver extends PlatformDriver {
  /// Channel implemented by the Android and iOS plugins.
  static const channel = MethodChannel('flutter_update_kit/store');

  /// True on Google Play installations.
  final bool android;

  /// Two-letter storefront code used for Apple lookup.
  final String country;

  /// Client for product metadata requests.
  final http.Client client;
  final bool _owns;
  int? _id;
  final _events = StreamController<StoreProgress>.broadcast();
  static StoreDriver? _owner;

  /// Connects a single Play progress listener or a storefront lookup client.
  StoreDriver(this.android, this.country, {http.Client? httpClient})
    : client = httpClient ?? http.Client(),
      _owns = httpClient == null {
    if (!android && !RegExp(r'^[a-zA-Z]{2}$').hasMatch(country)) {
      throw ArgumentError.value(country, 'country');
    }
    if (android) {
      if (_owner != null) {
        throw StateError('Dispose the previous Play session first');
      }
      _owner = this;
      channel.setMethodCallHandler((call) async {
        if (call.method != 'progress') throw MissingPluginException();
        final args = call.arguments as Map;
        if (!_events.isClosed) {
          _events.add((
            phase: args['phase'] as String,
            bytes: args['bytes'] as int,
            total: args['total'] as int,
            error: args['error'] as int,
          ));
        }
      });
    }
  }
  @override
  Stream<StoreProgress> get progress => _events.stream;

  @override
  Future<PlatformOffer?> check() async {
    if (android) {
      final info = await channel.invokeMapMethod<String, dynamic>('check');
      if (info == null) return null;
      return PlatformOffer(
        info['version'] as String,
        flexible: info['flexible'] == true,
        immediate: info['immediate'] == true,
        resume: info['resume'] == true,
        priority: info['priority'] as int,
        phase: info['phase'] as String,
      );
    }
    _id = null;
    final local = await channel.invokeMapMethod<String, String>('identity');
    if (local == null || (local['bundle'] ?? '').isEmpty) {
      throw StateError('Missing iOS identity');
    }
    final url = Uri.https('itunes.apple.com', '/lookup', {
      'bundleId': local['bundle']!,
      'entity': 'software',
      'country': country.toLowerCase(),
    });
    final data = await metadata(client, url);
    final records = (data['results'] as List).whereType<Map>().where(
      (e) => e['bundleId'] == local['bundle'] && e['kind'] == 'software',
    );
    if (records.isEmpty) {
      throw StateError('App not found in the selected storefront');
    }
    final item = records.single;
    final version = item['version'] as String;
    if (marketingVersion(version) <= marketingVersion(local['version']!)) {
      return null;
    }
    final id = item['trackId'] as int;
    if (id <= 0) throw const FormatException('Invalid App Store product');
    _id = id;
    return PlatformOffer(version, notes: item['releaseNotes'] as String? ?? '');
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    if (!android) {
      if (_id == null) throw StateError('Check the App Store first');
      return await channel.invokeMethod<bool>('open', {'id': _id}) ?? false;
    }
    if (offer.phase == 'ready') {
      return await channel.invokeMethod<bool>('complete', {
            'version': offer.version,
          }) ??
          false;
    }
    final fullScreen = offer.resume || immediate || !offer.flexible;
    if (!offer.resume && fullScreen && !offer.immediate) {
      throw StateError('Play did not allow the requested update mode');
    }
    return await channel.invokeMethod<bool>('start', {
          'version': offer.version,
          'immediate': fullScreen,
        }) ??
        false;
  }

  @override
  void dispose() {
    if (_owner == this) {
      channel.setMethodCallHandler(null);
      _owner = null;
    }
    unawaited(_events.close());
    if (_owns) client.close();
  }
}
