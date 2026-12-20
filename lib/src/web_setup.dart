// Browser entry point avoids the native updater and dart:io.
import 'platform_session.dart' as binding show setup;

/// Flutter session setup for a browser deployment.
abstract final class FlutterUpdateKit {
  /// Starts a session with an optional check after the first frame.
  /// Dispose the result when the host closes.
  static const setup = binding.setup;
}
