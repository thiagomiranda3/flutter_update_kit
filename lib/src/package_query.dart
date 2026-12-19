// Bound the lifetime and response size of native package metadata tools.
import 'dart:async';
import 'dart:io';

/// Read a small result from an application-selected metadata reader.
/// Keep arguments separate and never supply an executable from a feed.
Future<List<int>?> queryPackage(
  String executable,
  List<String> arguments, {
  required Map<String, String> environment,
  Duration timeout = const Duration(seconds: 15),
}) async {
  try {
    final query = await Process.start(
      executable,
      arguments,
      environment: environment,
    );
    var finished = false;
    final exit = query.exitCode.whenComplete(() => finished = true);
    void stop() {
      if (!finished) query.kill(ProcessSignal.sigkill);
    }

    final timer = Timer(timeout, stop);
    final output = <int>[];
    try {
      await Future.wait<void>([
        query.stdin.close(),
        query.stderr.drain<void>(),
        query.stdout.forEach((bytes) {
          if (output.length + bytes.length > 4096) {
            stop();
            throw const FormatException('Oversized package metadata');
          }
          output.addAll(bytes);
        }),
      ]);
      if (await exit != 0) return null;
      return output;
    } finally {
      timer.cancel();
      stop();
      await exit;
    }
  } on IOException {
    return null;
  } on FormatException {
    return null;
  }
}
