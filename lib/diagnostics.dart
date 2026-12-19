// Bounded diagnostics deliberately omit request paths, tokens and raw errors.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_update_kit/flutter_update_kit.dart';

class UpdateDiagnostics {
  final _entries = <Map<String, Object?>>[];
  late final StreamSubscription<UpdateEvent> _listener;
  UpdateDiagnostics(UpdateKit kit) {
    _listener = kit.events.listen((event) {
      if (event.phase == Phase.downloading &&
          _entries.lastOrNull?['phase'] == 'downloading') {
        _entries.removeLast();
      }
      _entries.add(
        Map.unmodifiable({
          'at': DateTime.now().toUtc().toIso8601String(),
          'phase': event.phase.name,
          'version': event.version,
          'received': event.received,
          'transferred': event.transferred,
          'total': event.total,
          if (event.error != null)
            'errorType': event.error.runtimeType.toString(),
        }),
      );
      if (_entries.length > 100) _entries.removeAt(0);
    });
  }
  List<Map<String, Object?>> snapshot() => List.unmodifiable(_entries);
  String exportJson() => jsonEncode({'schema': 1, 'events': snapshot()});
  Future<void> close() => _listener.cancel();
}
