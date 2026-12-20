// Shared Flutter entry point for the native and browser setup APIs.
part of 'platform_session.dart';

/// Start a session without waiting for metadata. Call after binding
/// initialization. The injected [updates] session is used as-is and
/// must be dedicated to this owner. Dispose the result when finished.
PlatformUpdates setup({
  required String version,
  String country = 'US',
  DesktopFeed? desktop,
  PlatformUpdates? updates,
  bool checkOnStart = true,
  Duration? checkInterval,
  CheckHistory? history,
  void Function(PlatformOffer? offer)? onChecked,
  void Function(Object error)? onError,
}) {
  _validateInterval(checkInterval);
  if (updates != null && (updates.isClosed || desktop != null)) {
    throw ArgumentError('Supply one open session or desktop configuration');
  }
  final session =
      updates ??
      PlatformUpdates(version: version, country: country, desktop: desktop);
  if (session._version != null && session._version != version) {
    throw ArgumentError('Installed version differs from the supplied session');
  }
  if (session._prompt ||
      session._waitingForFrame ||
      session._interval != null) {
    throw StateError('Session already scheduled');
  }
  if (history != null) {
    if (session._lastAttempt != null || session._history != null) {
      throw StateError('Configure history before the first check');
    }
    session._history = history;
    session._lastAttempt = history.lastAttempt;
    session._lastSuccess = history.lastSuccess;
    session._resumeFrom = history.resumeFrom;
    session._resumeRetryAt = history.retryAt;
  }
  session._version = version;
  session._interval = checkInterval;
  session._onChecked = onChecked;
  session._onError = onError;
  if (checkOnStart || checkInterval != null) {
    session._waitingForFrame = true;
    afterFirstFrame(() {
      if (session.isClosed) return;
      session._waitingForFrame = false;
      if (checkOnStart && session._applying == null) {
        session._automaticCheck();
      } else {
        session._schedule();
        session._notify();
      }
    });
  }
  return session;
}
