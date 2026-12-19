// Cooperative cancellation for read-only worker isolates. Let the worker
// close its file handles before the caller cleans up a partial download.
import 'dart:async';
import 'dart:isolate';

import 'package:http/http.dart' as http;

/// A sendable read task. Call the checkpoint between bounded async reads.
typedef FileRead<T> = Future<T> Function(void Function() checkpoint);

/// Wait for worker cleanup even when cancellation races isolate startup.
Future<T> runFileRead<T>(FileRead<T> read, Completer<void> abort) async {
  if (abort.isCompleted) throw http.RequestAbortedException(null);
  final ready = ReceivePort();
  ready.listen((message) {
    final control = message as SendPort;
    unawaited(abort.future.then((_) => control.send(null)));
  });
  try {
    final result = await _start(read, ready.sendPort);
    if (abort.isCompleted) throw http.RequestAbortedException(null);
    return result;
  } finally {
    ready.close();
  }
}

// Keep the caller's receive port, completer and client out of the closure.
Future<T> _start<T>(FileRead<T> read, SendPort ready) => Isolate.run(() async {
  final control = ReceivePort();
  var cancelled = false;
  control.listen((_) => cancelled = true);
  ready.send(control.sendPort);
  try {
    return await read(() {
      if (cancelled) throw http.RequestAbortedException(null);
    });
  } finally {
    control.close();
  }
});
