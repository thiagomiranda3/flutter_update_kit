// macOS native update cycle. Only Sparkle may install or restart the bundle.
/// Native macOS delivery using Sparkle or opt-in code-only trials.
library;

import 'dart:async';

import 'package:flutter/services.dart';

/// Snapshot of the Sparkle driver's preferences and activity.
class MacUpdateStatus {
  MacUpdateStatus._(Map<String, Object?> fields)
    : channel = fields['channel'] as String,
      busy = fields['busy'] as bool,
      canCheck = fields['canCheck'] as bool,
      automaticChecks = fields['automaticChecks'] as bool,
      automaticDownloads = fields['automaticDownloads'] as bool,
      allowsAutomaticUpdates = fields['allowsAutomaticUpdates'] as bool,
      readyBuild = fields['readyBuild'] as String?,
      readyId = fields['readyId'] as String?;

  /// Active Sparkle release channel.
  final String channel;

  /// Session activity, check availability and effective automatic update preferences.
  final bool busy,
      canCheck,
      automaticChecks,
      automaticDownloads,
      allowsAutomaticUpdates;

  /// Build waiting for consent or normal termination.
  final String? readyBuild;

  /// Opaque identity of this managed installation. Older plugins omit it.
  /// Valid only in the current application process.
  final String? readyId;
}

/// Coordinates the native Sparkle driver for the current application.
abstract final class MacUpdates {
  static const _channel = MethodChannel('flutter_update_kit/macos');
  static final _events = StreamController<Map<String, String>>.broadcast();
  static bool _installing = false;

  /// Native update events in delivery order.
  static Stream<Map<String, String>> get events => _events.stream;

  /// Call at launch. With manageRelaunch the host can install immediately
  /// on readyOnQuit. Sparkle still installs on normal application termination.
  static Future<void> start({String? channel, bool? manageRelaunch}) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'event') {
        _events.add(Map<String, String>.from(call.arguments));
      }
    });
    await _channel.invokeMethod<void>('start', {
      'channel': ?channel,
      'manageRelaunch': ?manageRelaunch,
    });
  }

  /// Reads current preferences and driver state.
  static Future<MacUpdateStatus> status() async {
    await start();
    final state = await _channel.invokeMapMethod<String, Object?>('status');
    return MacUpdateStatus._(state!);
  }

  /// Only change these persistent preferences in response to user choices.
  static Future<void> configure({bool? checks, bool? downloads}) async {
    await start();
    await _channel.invokeMethod<void>('configure', {
      'checks': ?checks,
      'downloads': ?downloads,
    });
  }

  /// Check metadata only, without presenting the standard install UI.
  static Future<void> probe() async {
    await start();
    await _channel.invokeMethod<void>('probe');
  }

  /// Requests the result of this specific information-only Sparkle cycle.
  /// Returns a map containing phase and optional build metadata. A null
  /// reply means the native plugin only supports the legacy [events] stream.
  static Future<Map<String, String>?> probeMetadata() async {
    await start();
    return _channel.invokeMapMethod<String, String>('probe', {
      'awaitResult': true,
    });
  }

  /// Starts an interactive check unless background delivery is requested.
  static Future<void> check({bool background = false}) async {
    await start();
    await _channel.invokeMethod<void>(background ? 'background' : 'check');
  }

  /// Flushes host data and hands off only the selected ready build.
  /// Pass the readyId from readyOnQuit to bind consent to that installation
  /// even if a new session has prepared the same build before this call.
  static Future<void> quitAndInstall({
    String? readyId,
    required String build,
    required Future<void> Function() flush,
  }) async {
    if (_installing) throw StateError('Installation already requested');
    _installing = true;
    try {
      final selected = await status();
      if (selected.readyBuild != build ||
          (readyId != null && selected.readyId != readyId)) {
        throw StateError('Update is not ready');
      }
      await flush();
      final current = await status();
      if (current.readyBuild != build ||
          current.channel != selected.channel ||
          current.readyId != selected.readyId) {
        throw StateError('Update changed while saving');
      }
      await _channel.invokeMethod<void>('install', {
        'build': build,
        'channel': selected.channel,
        'readyId': ?selected.readyId,
      });
    } finally {
      _installing = false;
    }
  }
}

/// Immutable state of the opt-in code loader. A null running or confirmed
/// sequence denotes the original application. The two may differ until restart.
typedef MacAotStatus = ({
  int highest,
  int? running,
  int? pending,
  int? trial,
  int? confirmed,
  int? previous,
});

/// Experimental. Requires a runner initialized with MacAOT.start() and an
/// embedded FlutterUpdateKitAOTPublicKey. Uses a separate key from Sparkle.
abstract final class MacAotUpdates {
  /// Reads the loader journal without starting Sparkle.
  static Future<MacAotStatus> status() async {
    final data = await MacUpdates._channel.invokeMapMethod<String, int>(
      'aotStatus',
    );
    if (data == null || data['highest'] == null) {
      throw StateError('Missing AOT journal');
    }
    return (
      highest: data['highest']!,
      running: data['running'],
      pending: data['pending'],
      trial: data['trial'],
      confirmed: data['confirmed'],
      previous: data['previous'],
    );
  }

  /// Withdraws the exact pending, trial or confirmed patch, in that order.
  /// Changes the next launch only. Save work before restarting. The high-water
  /// sequence stays fixed. Rolling back code does not roll back application data.
  static Future<void> rollback(int sequence) async {
    if (sequence <= 0) throw ArgumentError.value(sequence, 'sequence');
    await MacUpdates._channel.invokeMethod<void>('aotRollback', sequence);
  }

  /// Supply one signed aot-patch artifact. The next launch tries it once.
  static Future<void> stage(Uint8List patch) async {
    if (patch.length <= 248 || patch.length > 128 * 1024 * 1024 + 256) {
      throw const FormatException('Invalid macOS AOT patch length');
    }
    await MacUpdates._channel.invokeMethod<void>('aotStage', patch);
  }

  /// Call after the first healthy frame and successful storage startup.
  static Future<void> confirm() =>
      MacUpdates._channel.invokeMethod<void>('aotConfirm');
}
