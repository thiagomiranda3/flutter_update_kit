// Keep Dart-only desktop tools independent of Flutter engine libraries.
import 'platform_contract.dart';

/// Native and browser discovery require a Flutter host.
PlatformDriver createDriver(
  String version,
  String country,
  DesktopFeed? desktop,
) => throw UnsupportedError('Flutter host required for platform discovery');

/// A standalone Dart tool can use an injected driver with manual checks.
void afterFirstFrame(void Function() callback) =>
    throw UnsupportedError('Flutter binding required for automatic startup');
