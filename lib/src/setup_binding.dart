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
  void Function(PlatformOffer? offer)? onChecked,
  void Function(Object error)? onError,
}) {
  if (updates != null && (updates.isClosed || desktop != null)) {
    throw ArgumentError('Supply one open session or desktop configuration');
  }
  final session =
      updates ??
      PlatformUpdates(version: version, country: country, desktop: desktop);
  if (session._version != null && session._version != version) {
    throw ArgumentError('Installed version differs from the supplied session');
  }
  session._version = version;
  if (checkOnStart) {
    afterFirstFrame(() {
      if (session.isClosed) return;
      unawaited(
        session.check().then<void>(
          (offer) {
            if (!session.isClosed) onChecked?.call(offer);
          },
          onError: (Object error, StackTrace trace) {
            if (!session.isClosed) onError?.call(error);
          },
        ),
      );
    });
  }
  return session;
}
