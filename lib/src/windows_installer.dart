// Installer profiles are set by the host and never taken from the feed.
/// Locally configured Windows installer command-line conventions.
enum WindowsInstaller {
  /// Show the installer UI.
  interactive,

  /// Use Inno Setup silent flags.
  inno,

  /// Use the NSIS silent switch.
  nsis,
}
