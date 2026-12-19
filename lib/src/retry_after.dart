// Shared by native feed requests, browser deployment metadata and iOS
// lookups. Keep all retry dates relative to this client's clock.
import 'dart:math';

import 'package:http_parser/http_parser.dart' show parseHttpDate;

/// Resolve a Retry-After header to a local UTC deadline, capped at a day.
/// Use the response Date as the reference when both dates are available.
DateTime? retryDeadline(Map<String, String> headers, DateTime now) {
  final raw = headers['retry-after'];
  if (raw == null || raw.length > 64) return null;
  final value = raw.trim();
  const horizon = Duration(days: 1);
  if (RegExp(r'^[0-9]+$').hasMatch(value)) {
    final seconds = int.tryParse(value) ?? horizon.inSeconds;
    return now.add(Duration(seconds: min(seconds, horizon.inSeconds)));
  }
  DateTime? parse(String? text) {
    if (text == null || text.length > 64) return null;
    try {
      return parseHttpDate(text);
    } on FormatException {
      return null;
    }
  }

  final parsed = parse(value);
  if (parsed == null) return null;
  final reference = parse(headers['date']) ?? now;
  final wait = parsed.difference(reference);
  return now.add(wait > horizon ? horizon : wait);
}
