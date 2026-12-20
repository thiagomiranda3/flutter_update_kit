// Persist display timestamps only. Never restore offers or update decisions.
import 'dart:async';
import 'dart:convert';

/// Optional, host-owned history for one application, channel and feed.
/// Supply a previously saved string and an asynchronous replacement writer.
/// Keep the same instance across widget rebuilds. Reads are synchronous.
final class CheckHistory {
  final Future<void> Function(String value) _save;
  DateTime? _attempt, _success;
  Object? _writeError;
  String? _pending;
  Future<void>? _writing;

  /// Load a bounded record. An absent, malformed or future record is ignored.
  CheckHistory({String? initial, required this._save}) {
    if (initial == null || initial.length > 256) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      final data = jsonDecode(initial);
      if (data is! Map ||
          data.length != 3 ||
          data['schema'] != 1 ||
          !data.containsKey('success')) {
        return;
      }
      final attempt = data['attempt'];
      final success = data['success'];
      if (attempt is! int || attempt < 0 || attempt > now) return;
      if (success != null &&
          (success is! int || success < 0 || success > now)) {
        return;
      }
      _attempt = DateTime.fromMillisecondsSinceEpoch(attempt, isUtc: true);
      if (success is int) {
        _success = DateTime.fromMillisecondsSinceEpoch(success, isUtc: true);
      }
    } on FormatException {
      // Best-effort UI history. A broken preference must never prevent startup.
    }
  }

  /// Last completed check's start time, including failed attempts.
  DateTime? get lastAttempt => _attempt;

  /// Last successful check completion, including a current result.
  DateTime? get lastSuccess => _success;

  /// Last persistence error, cleared on the next successful write.
  /// This is private host information. Never include it in public logs.
  Object? get writeError => _writeError;

  /// Wait for queued writes. Inspect [writeError] after completion.
  Future<void> flush() async {
    while (_writing != null) {
      await _writing;
    }
  }

  /// Record display timestamps. At most one write and its newest successor
  /// are retained. A storage failure leaves the update operation untouched.
  void record(DateTime attempt, DateTime? success) {
    _attempt = attempt.toUtc();
    _success = success?.toUtc();
    _pending = jsonEncode({
      'schema': 1,
      'attempt': attempt.millisecondsSinceEpoch,
      'success': success?.millisecondsSinceEpoch,
    });
    _writing ??= Future.microtask(_drain);
  }

  Future<void> _drain() async {
    while (_pending != null) {
      final value = _pending!;
      _pending = null;
      try {
        await _save(value);
        _writeError = null;
      } on Object catch (error) {
        _writeError = error;
      }
    }
    _writing = null;
  }
}
