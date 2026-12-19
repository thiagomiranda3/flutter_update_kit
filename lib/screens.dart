// The isolate returns a JSON screen description. Widgets and actions are
// constructed here from trusted host primitives, below existing providers.
/// Restricted screen rendering with action identifiers supplied by the host.
library;

import 'dart:convert';

// flutter_eval and hosts still exchange SDK Material widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/logic.dart';

/// Displays a bounded set of text and button descriptions.
class ModuleScreen extends StatelessWidget {
  /// Validated screen title.
  final String title;
  final List<Widget> _children;
  const ModuleScreen._(this.title, this._children);

  /// Rejects unknown actions, long labels and unsupported widget descriptions.
  static ModuleScreen parse(Object? result, Map<String, VoidCallback> actions) {
    final data = (result is String ? jsonDecode(result) : result) as Map;
    String label(Object? s) {
      if (s is! String || s.length > 512) {
        throw const FormatException('Bad label');
      }
      return s;
    }

    final items = data['items'] as List;
    if (items.length > 64) throw const FormatException('Screen too large');
    final children = <Widget>[];
    for (final item in items.cast<Map>()) {
      final text = Text(label(item['text']));
      switch (item['type']) {
        case 'text':
          children.add(text);
        case 'button':
          final callback = actions[item['action']];
          if (callback == null) throw const FormatException('Unknown action');
          children.add(FilledButton(onPressed: callback, child: text));
        default:
          throw const FormatException('Invalid screen element');
      }
    }
    return ModuleScreen._(label(data['title']), children);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: SafeArea(child: ListView(children: _children)),
  );
}

/// Boots a worker to obtain a screen description.
extension ScreenUpdates on UpdateKit {
  /// Maps validated data to host widgets using the provided action table.
  Future<LoadedModule<ModuleScreen>?> bootScreen({
    required Map<String, VoidCallback> actions,
    Map<String, Object?> arguments = const {},
    Duration timeout = const Duration(seconds: 3),
  }) => bootLogic(
    validate: (value) => ModuleScreen.parse(value, actions),
    arguments: arguments,
    timeout: timeout,
  );
}
