/// Trusted widget bytecode for compatible desktop hosts.
library;

import 'dart:typed_data';

import 'package:dart_eval/dart_eval.dart';
import 'package:flutter_eval/flutter_eval.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

/// Build the same named entrypoint on the publisher and client.
Uint8List compileModule(Map<String, Map<String, String>> sources) =>
    (Compiler()..addPlugin(flutterEvalPlugin)).compile(sources).write();

/// Executes verified bytecode with the Flutter evaluator plugin.
extension DartModules on UpdateKit {
  /// Invokes the named entry point and requires a result of type T.
  Future<LoadedModule<T>?> bootDart<T>({
    String library = 'package:patch/main.dart',
    String function = 'main',
  }) {
    if (overlays) throw StateError('Use bootAssets for data overlays');
    return boot((bytes) {
      final runtime = Runtime(bytes.buffer)..addPlugin(flutterEvalPlugin);
      return runtime.executeLib(library, function) as T;
    });
  }
}
