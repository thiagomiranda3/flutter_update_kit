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
    if (overlays) throw StateError('Use bootAssets for data overlays');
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
  final Set<String> _functions;
  VerifiedLogic._(
    this._bytes,
    this.timeout, [
    this._functions = const {'main'},
  ]);

  /// Whether subsequent calls use only the compiled fallback.
  bool get disabled => _disabled;

  /// Runs the module or disables it after an error and executes the host fallback.
  Future<T> invoke<T>(Map<String, Object?> arguments, T Function() fallback) =>
      invokeFunction('main', arguments, fallback);

  /// Dispatches only to a name probed by the host during boot. All functions
  /// on the same verified service share a circuit breaker. A missing name
  /// falls back without executing any bytecode.
  Future<T> invokeFunction<T>(
    String function,
    Map<String, Object?> arguments,
    T Function() fallback,
  ) async {
    if (!_disabled && _functions.contains(function)) {
      try {
        return await _runLogic(
          _bytes,
          jsonEncode(arguments),
          'package:patch/main.dart',
          function,
          timeout,
        ) as T;
      } on Object {
        _disabled = true;
      }
    }
    return fallback();
  }
}

/// A host-owned input and result predicate for one named extension point.
/// Use non-sensitive inputs and deterministic checks for each function.
class ServiceProbe<T> {
  /// Primitive arguments keyed by the parameter names in the signed module.
  final Map<String, Object?> sample;

  /// Local acceptance criterion for the marshalled result.
  final bool Function(T value) accepts;

  /// Makes a defensive copy of the caller's parameter mapping.
  ServiceProbe(Map<String, Object?> sample, this.accepts)
    : sample = Map.unmodifiable(sample);

  bool _accept(Object? value) => value is T && accepts(value);
}

/// Connects verified logic to an existing typed service.
extension HybridUpdates on UpdateKit {
  /// Run a non-sensitive contract probe before exposing a callable service.
  Future<LoadedModule<VerifiedLogic>?> bootService<T>({
    required Map<String, Object?> sample,
    required bool Function(T value) accepts,
    Duration timeout = const Duration(seconds: 2),
  }) {
    return bootServices({
      'main': ServiceProbe<T>(sample, accepts),
    }, timeout: timeout);
  }

  /// Probes each registered function in a fresh isolate before exposing any
  /// of them. Rejects the candidate as a unit if one method is incompatible.
  /// [timeout] applies to each probe and runtime invocation.
  Future<LoadedModule<VerifiedLogic>?> bootServices(
    Map<String, ServiceProbe<Object?>> probes, {
    Duration timeout = const Duration(seconds: 2),
  }) {
    if (timeout <= Duration.zero ||
        overlays ||
        probes.isEmpty ||
        probes.length > 16 ||
        probes.keys.any(
          (name) => !RegExp(r'^[A-Za-z][A-Za-z0-9_]*$').hasMatch(name),
        )) {
      throw ArgumentError('Expected one to sixteen public service functions');
    }
    final contract = Map<String, ServiceProbe<Object?>>.unmodifiable(probes);
    final inputs = contract.map(
      (name, probe) => MapEntry(name, jsonEncode(probe.sample)),
    );
    return boot((bytes) async {
      for (final entry in contract.entries) {
        final result = await _runLogic(
          bytes,
          inputs[entry.key]!,
          'package:patch/main.dart',
          entry.key,
          timeout,
        );
        if (!entry.value._accept(result)) {
          throw FormatException('Service probe failed for ${entry.key}');
        }
      }
      return VerifiedLogic._(bytes, timeout, Set.unmodifiable(contract.keys));
    });
  }
}
