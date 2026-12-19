// Deterministic worker cancellation without large downloads or timing benchmarks.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/src/file_read.dart';
import 'package:http/http.dart' as http;

FileRead<int> _readUntilStopped(String path, SendPort ready) => (check) async {
  final input = await File(path).open();
  ready.send(null);
  try {
    for (var i = 0; i < 5000; i++) {
      check();
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    return 0;
  } finally {
    await input.close();
    await File('$path.closed').create();
  }
};

void main() {
  test('cancel an active reader and wait for the finally block', () async {
    final abort = Completer<void>();
    final ready = ReceivePort();
    final root = await Directory.systemTemp.createTemp('kit-reader-');
    addTearDown(() => root.delete(recursive: true));
    final input = await File('${root.path}/data').create();
    final task = _readUntilStopped(input.path, ready.sendPort);
    final result = expectLater(
      runFileRead(task, abort),
      throwsA(isA<http.RequestAbortedException>()),
    );
    await ready.first;
    abort.complete();
    await result.timeout(const Duration(seconds: 5));
    expect(await File('${input.path}.closed').exists(), isTrue);
    await input.delete();
  });

  test(
    'cancel before starting and preserve normal read results and errors',
    () async {
      await expectLater(
        runFileRead<int>((_) async => 42, Completer<void>()..complete()),
        throwsA(isA<http.RequestAbortedException>()),
      );
      expect(await runFileRead<int>((_) async => 42, Completer<void>()), 42);
      await expectLater(
        runFileRead<int>(
          (_) async => throw const FileSystemException(),
          Completer<void>(),
        ),
        throwsA(isA<FileSystemException>()),
      );
    },
  );
}
