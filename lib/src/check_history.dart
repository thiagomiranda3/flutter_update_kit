// Persist timing hints only. Never restore offers or update decisions.
import 'dart:async';
import 'dart:convert';

/// Optional, host-owned history for one application, channel and feed.
/// Supply a previously saved string and an asynchronous replacement writer.
/// Keep the same instance across widget rebuilds. Reads are synchronous.
final class CheckHistory {
  final Future<void> Function(String value) _save;

  /// Resume automatic polling across restarts. Requires the host to opt in
  /// on both write and read, scoped by app, installed version, channel and
  /// feed. A current result delays the next startup check by the remaining
  /// configured interval. An offer always requires a fresh check. A failed
  /// check can carry a retry deadline, capped at one day. Manual checks
  /// remain explicit. This cannot enable polling or restore an approval.
  final bool resumeSchedule;
  DateTime? _attempt, _success, _retryAt;
  bool _current = false;
  Object? _writeError;
  String? _pending;
  Future<void>? _writing;

  /// Load a bounded record. An absent, malformed or future record is ignored.
  CheckHistory({
    String? initial,
    required this._save,
    this.resumeSchedule = false,
  }) {
    if (initial == null || initial.length > 256) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      final data = jsonDecode(initial);
      if (data is! Map || !data.containsKey('success')) return;
      final schedule = data['schema'] == 2;
      if (schedule) {
        if (data.length != 5 ||
            data['current'] is! bool ||
            !data.containsKey('retryAt')) {
          return;
        }
      } else if (data['schema'] != 1 || data.length != 3) {
        return;
      }
      final attempt = data['attempt'];
      final success = data['success'];
      if (attempt is! int || attempt < 0 || attempt > now) return;
      if (success != null &&
          (success is! int || success < 0 || success > now)) {
        return;
      }
      if (schedule && resumeSchedule) {
        final retry = data['retryAt'];
        if (retry != null &&
            (retry is! int ||
                retry < attempt ||
                retry > now + const Duration(days: 1).inMilliseconds)) {
          return;
        }
        if (data['current'] == true) {
          if (success is! int || success < attempt || retry != null) return;
          _current = true;
        } else if (retry is int && retry > now) {
          _retryAt = DateTime.fromMillisecondsSinceEpoch(retry, isUtc: true);
        }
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

  /// Completion of the latest check if it found no offer and polling can resume.
  DateTime? get resumeFrom => _current ? _success : null;

  /// Optional driver cooldown saved with a failed check.
  DateTime? get retryAt => _retryAt;

  /// Last persistence error, cleared on the next successful write.
  /// This is private host information. Never include it in public logs.
  Object? get writeError => _writeError;

  /// Wait for queued writes. Inspect [writeError] after completion.
  Future<void> flush() async {
    while (_writing != null) {
      await _writing;
    }
  }

  /// Record timestamps and optional scheduling hints. At most one write and
  /// its newest successor are retained. Storage failures leave checks intact.
  void record(
    DateTime attempt,
    DateTime? success, {
    bool current = false,
    DateTime? retryAt,
  }) {
    _attempt = attempt.toUtc();
    _success = success?.toUtc();
    _current = resumeSchedule && current && success != null;
    _retryAt = null;
    if (resumeSchedule && !_current && retryAt != null) {
      final now = DateTime.now().toUtc();
      final cap = now.add(const Duration(days: 1));
      if (retryAt.isAfter(now)) {
        _retryAt = retryAt.isAfter(cap) ? cap : retryAt.toUtc();
      }
    }
    _pending = jsonEncode({
      'schema': resumeSchedule ? 2 : 1,
      if (resumeSchedule) ...{
        'current': _current,
        'retryAt': _retryAt?.millisecondsSinceEpoch,
      },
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
