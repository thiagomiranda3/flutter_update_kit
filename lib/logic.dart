// AOT-friendly logic patches. Keep the Flutter widget tree native and run
// trusted EVC in a disposable Dart isolate with a bounded execution time.
import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dart_eval/dart_eval.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

Uint8List compileLogic(Map<String, Map<String, String>> sources) =>
    Compiler().compile(sources).write();

typedef _Job = ({
  SendPort port,
  TransferableTypedData bytes,
  String library,
  String function,
  String arguments,
});

Future<void> _evaluate(_Job job) async {
  final runtime = Runtime(job.bytes.materialize());
  final args = jsonDecode(job.arguments) as Map<String, dynamic>;
  final result = await runtime.executeLib(
    job.library,
    job.function,
    arguments: args,
  );
  Isolate.exit(job.port, jsonEncode(result));
}

Future<Object?> _runLogic(
  Uint8List bytes,
  String arguments,
  String library,
  String function,
  Duration timeout,
) async {
  final port = ReceivePort();
  Isolate? worker;
  try {
    worker = await Isolate.spawn<_Job>(
      _evaluate,
      (
        port: port.sendPort,
        bytes: TransferableTypedData.fromList([bytes]),
        library: library,
        function: function,
        arguments: arguments,
      ),
      onError: port.sendPort,
      onExit: port.sendPort,
      debugName: 'update-kit-logic',
    );
    final value = await port.first.timeout(timeout);
    if (value is! String) {
      throw StateError('Module exited without a JSON result');
    }
    return jsonDecode(value);
  } finally {
    worker?.kill(priority: Isolate.immediate);
    port.close();
  }
}

extension LogicModules on UpdateKit {
  /// Input and output cross the worker boundary as JSON data. A timeout,
  /// runtime error or validation failure follows the normal boot rollback.
  /// Only pass an ABI-compatible, non-sensitive health-check input at boot.
  Future<LoadedModule<T>?> bootLogic<T>({
    required T Function(Object?) validate,
    Map<String, Object?> arguments = const {},
    String library = 'package:patch/main.dart',
    String function = 'main',
    Duration timeout = const Duration(seconds: 3),
  }) {
    if (timeout <= Duration.zero) throw ArgumentError.value(timeout, 'timeout');
    final encoded = jsonEncode(arguments);
    return boot(
      (bytes) async =>
          validate(await _runLogic(bytes, encoded, library, function, timeout)),
    );
  }
}
