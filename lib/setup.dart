/// Optional cross-platform setup and an application-owned update prompt.
library;

import 'package:flutter/widgets.dart';

import 'platform_updates.dart';
import 'src/platform_session.dart' as binding show setup;
import 'update_prompt.dart';

export 'desktop.dart'
    if (dart.library.js_interop) 'src/web_setup.dart'
    show FlutterUpdateKit;
export 'platform_updates.dart';
export 'update_prompt.dart';

/// Own one update session for a Material subtree. The initial release
/// check runs after the first frame. Use [of] to access it below the
/// provider. Keep the provider mounted while changing pages.
class UpdateKitProvider extends StatefulWidget {
  /// Installed version including build metadata where applicable.
  final String version;

  /// Two-letter App Store country.
  final String country;

  /// Signed feed and host exit hooks for Windows or Linux.
  final DesktopFeed? desktop;

  /// Optional dedicated session for a custom backend. Ownership transfers
  /// to the provider. Never share it across providers or reuse after disposal.
  final PlatformUpdates? updates;

  /// Subtree to keep mounted through checks and prompts.
  final Widget child;

  /// Localized prompt text.
  final UpdatePromptLabels labels;

  /// Optional host preferences for this session. Keep this object stable
  /// for its lifetime, and use separate histories for independent feeds.
  final CheckHistory? history;

  /// Optional foreground polling interval.
  final Duration? checkInterval;

  /// Additional local policy for blocking dismissal.
  final bool Function(PlatformOffer)? require;

  /// Receives checks or action errors while the provider remains mounted.
  final void Function(Object)? onError;

  /// Save work before handoff. Return false to veto.
  final Future<bool> Function()? beforeApply;

  /// Request separate download and restart approval on supported platforms.
  final bool separateDownload;

  /// Place inside a MaterialApp. Keep feed and session identities stable.
  const UpdateKitProvider({
    super.key,
    required this.version,
    required this.child,
    this.country = 'US',
    this.desktop,
    this.updates,
    this.labels = const UpdatePromptLabels(),
    this.checkInterval,
    this.history,
    this.require,
    this.onError,
    this.beforeApply,
    this.separateDownload = false,
  });

  /// Returns the nearest owned session. Rebuilds on session replacement.
  static PlatformUpdates of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<_UpdateScope>();
    if (scope == null) throw StateError('No UpdateKitProvider ancestor');
    return scope.updates;
  }

  @override
  State<UpdateKitProvider> createState() => _ProviderState();
}

class _ProviderState extends State<UpdateKitProvider> {
  late PlatformUpdates _updates;

  PlatformUpdates _open() => binding.setup(
    version: widget.version,
    country: widget.country,
    desktop: widget.desktop,
    updates: widget.updates,
    history: widget.history,
    // The prompt owns the initial check, lifecycle and foreground timer.
    checkOnStart: false,
  );

  @override
  void initState() {
    super.initState();
    _updates = _open();
  }

  @override
  void didUpdateWidget(UpdateKitProvider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.updates != oldWidget.updates ||
        (widget.updates == null &&
            (widget.version != oldWidget.version ||
                widget.country != oldWidget.country ||
                widget.desktop != oldWidget.desktop))) {
      _updates.dispose();
      _updates = _open();
    }
  }

  @override
  void dispose() {
    _updates.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _UpdateScope(
    updates: _updates,
    child: UpdatePrompt(
      updates: _updates,
      deferFirstCheck: true,
      labels: widget.labels,
      beforeApply: widget.beforeApply,
      separateDownload: widget.separateDownload,
      checkInterval: widget.checkInterval,
      require: widget.require,
      onError: widget.onError,
      child: widget.child,
    ),
  );
}

class _UpdateScope extends InheritedWidget {
  final PlatformUpdates updates;
  const _UpdateScope({required this.updates, required super.child});

  @override
  bool updateShouldNotify(_UpdateScope oldWidget) =>
      updates != oldWidget.updates;
}
