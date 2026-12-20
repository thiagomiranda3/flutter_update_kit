/// Cross-platform release checks, store handoff and user-approved browser reloads.
///
/// {@canonicalFor platform_session}
/// {@canonicalFor platform_contract}
/// {@canonicalFor check_history}
/// {@canonicalFor desktop_config}
/// {@canonicalFor platform_status}
/// {@canonicalFor check_history.CheckHistory}
/// {@canonicalFor desktop_config.DesktopConfig}
/// {@canonicalFor platform_contract.CheckCooldown}
/// {@canonicalFor platform_contract.DesktopFeed}
/// {@canonicalFor platform_contract.DownloadControl}
/// {@canonicalFor platform_contract.GitHubDesktopFeed}
/// {@canonicalFor platform_contract.InstallerStaging}
/// {@canonicalFor platform_contract.PausableDownload}
/// {@canonicalFor platform_contract.PlatformDriver}
/// {@canonicalFor platform_contract.PlatformOffer}
/// {@canonicalFor platform_contract.StoreProgress}
/// {@canonicalFor platform_contract.TransferMetrics}
/// {@canonicalFor platform_session.PlatformUpdates}
/// {@canonicalFor platform_status.PlatformOperation}
/// {@canonicalFor platform_status.PlatformStatus}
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
