// Sparkle owns final interactive selection, consent and installation.
// A metadata probe should never open the native install window by itself.
import 'dart:async';

import '../macos.dart';
import 'platform_contract.dart';

/// macOS backend for PlatformUpdates. Owns only its event subscription.
class SparkleDriver extends PlatformDriver {
  Completer<void>? _cancel;
  bool _closed = false;
  PlatformOffer? _offer;

  @override
  Future<PlatformOffer?> check() async {
    if (_cancel != null || _closed) {
      throw StateError('Sparkle driver closed or busy');
    }
    final cancel = _cancel = Completer<void>();
    _offer = null;
    final response = Completer<Map<String, String>>();
    final sub = MacUpdates.events.listen((event) {
      if (!response.isCompleted &&
          const {
            'current',
            'available',
            'aborted',
            'cancelled',
          }.contains(event['phase'])) {
        response.complete(event);
      }
    });
    try {
      final event = await Future.any<Map<String, String>>([
        // An older plugin only acknowledges the probe. New plugins return
        // the exact cycle result, even if unrelated events arrived first.
        MacUpdates.probeMetadata().then(
          (result) async => result ?? await response.future,
        ),
        cancel.future.then((_) => throw StateError('Sparkle driver closed')),
      ]).timeout(const Duration(seconds: 30));
      if (_closed) throw StateError('Sparkle driver closed');
      switch (event['phase']) {
        case 'available':
          final version = event['version'];
          if (version == null || version.isEmpty) {
            throw const FormatException('Missing Sparkle version');
          }
          return _offer = PlatformOffer(
            version,
            build: event['build'],
            critical: event['critical'] == 'true',
            notes: event['notes'] ?? '',
          );
        case 'current':
          return null;
        default:
          throw StateError('Sparkle check failed');
      }
    } finally {
      _cancel = null;
      await sub.cancel();
    }
  }

  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    if (_closed || !identical(offer, _offer)) {
      throw StateError('Stale Sparkle offer');
    }
    await MacUpdates.check();
    _offer = null;
    return true;
  }

  @override
  void dispose() {
    _offer = null;
    if (_closed) return;
    _closed = true;
    _cancel?.complete();
  }
}
