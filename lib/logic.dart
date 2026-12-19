// AOT-friendly logic patches. Keep the Flutter widget tree native and run
// trusted EVC in a disposable Dart isolate with a bounded execution time.
/// Optional bytecode worker for small, trusted JSON-based computations.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dart_eval/dart_eval.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

/// Compiles offline source libraries to a bytecode artifact.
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

/// Boots trusted logic modules in disposable workers.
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

/// Only verified module bytes can create an instance. A failed call disables
/// this instance for the session and runs the host-supplied AOT fallback.
class VerifiedLogic {
  final Uint8List _bytes;

  /// Maximum duration for each worker invocation.
  final Duration timeout;
  bool _disabled = false;
  VerifiedLogic._(this._bytes, this.timeout);

  /// Whether subsequent calls use only the compiled fallback.
  bool get disabled => _disabled;

  /// Runs the module or disables it after an error and executes the host fallback.
  Future<T> invoke<T>(
    Map<String, Object?> arguments,
    T Function() fallback,
  ) async {
    if (!_disabled) {
      try {
        return await _runLogic(
          _bytes,
          jsonEncode(arguments),
          'package:patch/main.dart',
          'main',
          timeout,
        ) as T;
      } on Object {
        _disabled = true;
      }
    }
    return fallback();
  }
}

/// Connects verified logic to an existing typed service.
extension HybridUpdates on UpdateKit {
  /// Run a non-sensitive contract probe before exposing a callable service.
  Future<LoadedModule<VerifiedLogic>?> bootService<T>({
    required Map<String, Object?> sample,
    required bool Function(T value) accepts,
    Duration timeout = const Duration(seconds: 2),
  }) {
    if (timeout <= Duration.zero || overlays) {
      throw ArgumentError('Invalid logic contract');
    }
    return boot((bytes) async {
      final result = await _runLogic(
        bytes,
        jsonEncode(sample),
        'package:patch/main.dart',
        'main',
        timeout,
      );
      if (result is! T || !accepts(result)) {
        throw const FormatException('Service probe failed');
      }
      return VerifiedLogic._(bytes, timeout);
    });
  }
}
