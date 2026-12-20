// Bounded diagnostics deliberately omit request paths, tokens and raw errors.
/// Redacted, in-memory diagnostics for update support requests.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_update_kit/flutter_update_kit.dart';

/// Retains the latest 100 events and coalesces adjacent download samples.
class UpdateDiagnostics {
  final _entries = <Map<String, Object?>>[];
  late final StreamSubscription<UpdateEvent> _listener;

  /// Starts listening immediately. Call [close] before disposing the kit.
  UpdateDiagnostics(UpdateKit kit) {
    _listener = kit.events.listen((event) {
      if (event.phase == Phase.downloading &&
          _entries.lastOrNull?['phase'] == 'downloading') {
        _entries.removeLast();
      }
      final error = event.error;
      _entries.add(
        Map.unmodifiable({
          'at': DateTime.now().toUtc().toIso8601String(),
          'phase': event.phase.name,
          'version': event.version,
          'received': event.received,
          'transferred': event.transferred,
          'total': event.total,
          if (event.bytesPerSecond > 0) 'bytesPerSecond': event.bytesPerSecond,
          if (error != null) 'errorType': error.runtimeType.toString(),
          if (error is UpdateSpaceException) 'spacePhase': error.phase.name,
          if (error is TransferLimitException) ...{
            'transferLimit': error.limit,
            'committedBytes': error.committed,
            'requestedBytes': error.requested,
          },
          if (error is UpdateHttpException) ...{
            'statusCode': error.statusCode,
            'fromCooldown': error.fromCooldown,
            'retryAt': ?error.retryAt?.toIso8601String(),
          },
        }),
      );
      if (_entries.length > 100) _entries.removeAt(0);
    });
  }

  /// Returns an immutable copy ordered from oldest to newest.
  List<Map<String, Object?>> snapshot() => List.unmodifiable(_entries);

  /// Encodes schema 1 without feed URLs, credentials or error messages.
  String exportJson() => jsonEncode({'schema': 1, 'events': snapshot()});

  /// Freeze a local attachment and let the host display the exact JSON.
  ///
  /// Return the reviewed bytes as a string only on approval. Cancelling
  /// returns null. No disk access or sharing takes place here. A host should
  /// request separate permission before sending a saved attachment.
  Future<String?> reviewAttachment(
    Future<bool> Function(String json) review,
  ) async {
    final attachment = exportJson();
    return await review(attachment) ? attachment : null;
  }

  /// Stops collecting events without disposing the observed kit.
  Future<void> close() => _listener.cancel();
}
