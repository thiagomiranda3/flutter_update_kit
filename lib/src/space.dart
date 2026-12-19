// Keep estimates local. Hosts can explain a shortage without parsing paths
// or using the same volume for the download and the eventual installation.
import 'dart:io';

/// The operation that could not fit on its destination volume.
enum UpdateSpacePhase {
  /// Remaining bytes of a native installer, module or AOT transfer.
  download,

  /// Preparation before native installer handoff.
  install,

  /// Both the replacement AppImage and backup of the running image.
  appImageBackup,

  /// Unchanged runner files plus the reconstructed code image.
  runnerStaging,
}

/// A failed space estimate. A later filesystem write can still fail even
/// after successful preflight, for example if another app uses the volume.
class UpdateSpaceException extends FileSystemException {
  /// Which estimate failed.
  final UpdateSpacePhase phase;

  /// Estimated bytes to write, excluding the configured reserve.
  final int requiredBytes;

  /// Bytes reported free by the host probe before reserving space.
  final int availableBytes;

  /// Additional free space requested by the host.
  final int reserveBytes;

  UpdateSpaceException._(
    this.phase,
    this.requiredBytes,
    this.availableBytes,
    this.reserveBytes,
  ) : super(switch (phase) {
        UpdateSpacePhase.download => 'Insufficient download space',
        UpdateSpacePhase.install => 'Insufficient install space',
        UpdateSpacePhase.appImageBackup =>
          'Insufficient space for AppImage backup',
        UpdateSpacePhase.runnerStaging => 'Insufficient runner staging space',
      });
}

/// Check the selected volume without adding a possibly large reserve to
/// the estimate. A negative probe is an invalid reading, not a shortage.
void requireUpdateSpace(
  UpdateSpacePhase phase, {
  required int requiredBytes,
  required int availableBytes,
  required int reserveBytes,
}) {
  if (requiredBytes < 0 || availableBytes < 0 || reserveBytes < 0) {
    throw const FileSystemException('Invalid update space estimate');
  }
  if (availableBytes - reserveBytes < requiredBytes) {
    throw UpdateSpaceException._(
      phase,
      requiredBytes,
      availableBytes,
      reserveBytes,
    );
  }
}
