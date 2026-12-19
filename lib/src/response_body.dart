// Explicitly cancel the body subscription even with an HTTP adapter that
// ignores AbortableRequest. Keep backpressure until each disk write finishes.
import 'dart:async';

import 'package:http/http.dart' as http;

/// Reads one response, waiting at most [idleTimeout] for each network chunk.
Future<void> consumeBody(
  http.StreamedResponse response,
  Uri uri,
  Completer<void> abort,
  FutureOr<void> Function(List<int>) consume, {
  Duration? idleTimeout,
}) async {
  final iterator = StreamIterator(response.stream);
  // One listener per request, independent of the number of chunks. Cancelling
  // an iterator completes a pending moveNext even if transport cleanup stalls.
  void cancel() => iterator.cancel().ignore();
  unawaited(abort.future.then((_) => cancel()));
  try {
    while (true) {
      final pending = iterator.moveNext();
      final more = await (idleTimeout == null
          ? pending
          : pending.timeout(idleTimeout));
      if (abort.isCompleted) throw http.RequestAbortedException(uri);
      if (!more) return;
      await consume(iterator.current);
    }
  } finally {
    cancel();
  }
}

/// Detaches an unread body without waiting on a custom adapter's cleanup.
void discardBody(http.StreamedResponse response) =>
    response.stream.listen(null).cancel().ignore();
