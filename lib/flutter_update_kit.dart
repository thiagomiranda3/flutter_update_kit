/// Native signed update engine, or the cross-platform session in browsers.
library;

export 'src/core.dart'
    if (dart.library.js_interop) 'platform_updates.dart'
    hide GitHubBaseline;
