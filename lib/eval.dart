// Optional import for trusted Dart bytecode. Never grant a runtime broad
// permissions. The embedding app defines the exposed API and ABI identifier.
import 'dart:typed_data';

import 'package:dart_eval/dart_eval.dart';
import 'package:flutter_eval/flutter_eval.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

/// Build the same named entrypoint on the publisher and client.
Uint8List compileModule(Map<String, Map<String, String>> sources) =>
    (Compiler()..addPlugin(flutterEvalPlugin)).compile(sources).write();

extension DartModules on UpdateKit {
  Future<LoadedModule<T>?> bootDart<T>({
    String library = 'package:patch/main.dart',
    String function = 'main',
  }) => boot((bytes) {
    final runtime = Runtime(bytes.buffer)..addPlugin(flutterEvalPlugin);
    return runtime.executeLib(library, function) as T;
  });
}
