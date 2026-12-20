// Portable error for applications sharing their update storage.
/// Another cooperating updater currently owns this installation's storage.
/// Retry from a fresh check after the owner exits or closes its session.
final class UpdateStorageBusy implements Exception {
  /// A nonblocking attempt to acquire the app's update lock failed.
  const UpdateStorageBusy();

  @override
  String toString() => 'Update storage is already in use';
}
