/// Cross-platform release checks, store handoff and user-approved browser reloads.
library;

export 'src/check_history.dart' show CheckHistory;
export 'src/desktop_config.dart' show DesktopConfig;
export 'src/github_releases.dart' show GitHubReleases;
export 'src/platform_contract.dart'
    show
        DesktopFeed,
        GitHubDesktopFeed,
        CheckCooldown,
        DownloadControl,
        InstallerStaging,
        PausableDownload,
        PlatformDriver,
        PlatformOffer,
        StoreProgress,
        TransferMetrics;
export 'src/storage_busy.dart' show UpdateStorageBusy;
export 'src/windows_installer.dart' show WindowsInstaller;

export 'src/platform_status.dart' show PlatformOperation, PlatformStatus;
export 'src/platform_session.dart' show PlatformUpdates;
