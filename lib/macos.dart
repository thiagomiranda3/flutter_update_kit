// macOS full app updater. Sparkle owns download, UI, validation and relaunch.
import 'dart:async';

import 'package:flutter/services.dart';

abstract final class MacUpdates {
  static const _channel = MethodChannel('flutter_update_kit/macos');

  static final _events = StreamController<Map<String, String>>.broadcast();

  static Stream<Map<String, String>> get events => _events.stream;

  /// Initialize Sparkle using the host application's Info.plist.
  static Future<void> start() async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'event') {
        _events.add(Map<String, String>.from(call.arguments));
      }
    });
    await _channel.invokeMethod<void>('start');
  }

  /// Starts a check. Completion means the check started, not installation.
  static Future<void> check({bool background = false}) async {
    await start();
    await _channel.invokeMethod<void>(background ? 'background' : 'check');
  }
}
