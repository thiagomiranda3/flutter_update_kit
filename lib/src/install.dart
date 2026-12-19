// Host chooses when to close. Never execute installer arguments from a feed.
part of 'core.dart';

/// Verifies staged native installers and dispatches platform-specific installation.
extension DesktopInstallation on UpdateKit {
  /// Restores a downloaded installer after restart, checking its signature
  /// and its bytes again before handing it to the platform.
  Future<Release?> pendingInstaller() =>
      _run(() async => (await _installer())?.release);

  Future<({File file, Release release})?> _installer() async {
    final state = await _read();
    final id = state['installer'];
    if (id == null) return null;
    final release = await _cached(id);
    if (!await _permitted(release, activating: true)) return null;
    final asset = release.installer;
    if (asset == null) throw const FormatException('Missing installer');
    final file = _file('$id${p.extension(asset.name)}');
    _require(
      _version(release.version) > _version(state['floor'] ?? current) &&
          await _valid(file, asset),
      'Invalid staged installer',
    );
    return (file: file, release: release);
  }

  /// Call only after consent. Save the session and exit after this returns.
  /// Replacing an AppImage requires launching from a writable AppImage.
  Future<void> launchInstaller({
    bool restart = true,
    WindowsInstaller windowsInstaller = WindowsInstaller.interactive,
    Release? expected,
  }) => _run(() async {
    final staged = await _installer();
    if (staged == null) throw StateError('No staged installer');
    if (expected != null && !expected._sameRelease(staged.release)) {
      throw StateError('Installer changed while preparing to quit');
    }
    final trust = installerTrust;
    if (trust != null && !await trust(staged.file)) {
      throw const FormatException('Installer rejected by native trust policy');
    }
    if (_closed || _cancelled) throw http.RequestAbortedException(feed);
    final verify = verifyPackage;
    if (verify != null) {
      final approved = await verify(
        staged.file.absolute.path,
        staged.release.version,
      );
      if (_closed || _cancelled) throw http.RequestAbortedException(feed);
      if (!approved) {
        throw const FormatException('Installer rejected by package policy');
      }
    }
    final free = freeBytes;
    if (free != null) {
      requireUpdateSpace(
        UpdateSpacePhase.install,
        requiredBytes: staged.release.installer!.size,
        availableBytes: await free(staged.file.parent),
        reserveBytes: reserveBytes,
      );
    }
    // Preflight may wait for native policy UI or application callbacks.
    // Discard a handoff superseded or cancelled during that time.
    if (_closed || _cancelled) throw http.RequestAbortedException(feed);
    if (recheckInstallers) await _recheckInstaller(staged.release);
    if (free != null || trust != null || verify != null || recheckInstallers) {
      final current = await _installer();
      _require(
        current != null &&
            current.file.path == staged.file.path &&
            current.release._sameRelease(staged.release),
        'Staged installer changed during preflight',
      );
    }
    if (_closed || _cancelled) throw http.RequestAbortedException(feed);
    _emit(Phase.installing, version: staged.release.version);
    final extension = p.extension(staged.file.path);
    if (Platform.isWindows &&
        target.startsWith('windows-') &&
        extension == '.msix') {
      final windows = Platform.environment['SystemRoot'];
      if (windows == null) throw UnsupportedError('Missing Windows desktop');
      await Process.start(p.join(windows, 'explorer.exe'), [
        staged.file.absolute.path,
      ], mode: ProcessStartMode.detached);
    } else if (Platform.isLinux &&
        target.startsWith('linux-') &&
        ['.deb', '.rpm'].contains(extension)) {
      await Process.start('/usr/bin/xdg-open', [
        staged.file.absolute.path,
      ], mode: ProcessStartMode.detached);
    } else if (Platform.isWindows && target.startsWith('windows-')) {
      await Process.start(staged.file.absolute.path, switch (windowsInstaller) {
        WindowsInstaller.interactive => const <String>[],
        WindowsInstaller.inno => [
          '/SILENT',
          '/NORESTART',
          if (restart) '/RELAUNCH',
        ],
        WindowsInstaller.nsis => [
          '/S',
          '--updated',
          if (restart) '--force-run',
        ],
      }, mode: ProcessStartMode.detached);
    } else if (Platform.isLinux && target.startsWith('linux-')) {
      final path = Platform.environment['APPIMAGE'];
      if (path == null ||
          !p.isAbsolute(path) ||
          !path.endsWith('.AppImage') ||
          await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.file) {
        throw UnsupportedError('Requires a regular AppImage');
      }
      final current = File(path);
      if (free != null) {
        requireUpdateSpace(
          UpdateSpacePhase.appImageBackup,
          requiredBytes:
              staged.release.installer!.size + await current.length(),
          availableBytes: await free(current.parent),
          reserveBytes: reserveBytes,
        );
        if (_closed || _cancelled) throw http.RequestAbortedException(feed);
      }
      final dir = await current.parent.createTemp('.update-');
      final replacement = File(p.join(dir.path, 'next.AppImage'));
      final backup = File(p.join(dir.path, 'previous.AppImage'));
      bool preserveBackup = false;
      try {
        await staged.file.copy(replacement.path);
        _require(
          await _valid(replacement, staged.release.installer!),
          'Damaged copy',
        );
        final mode = await Process.run('/bin/chmod', ['755', replacement.path]);
        if (mode.exitCode != 0) {
          throw FileSystemException('Cannot make AppImage executable');
        }
        await current.copy(backup.path);
        if (_closed || _cancelled) throw http.RequestAbortedException(feed);
        await replacement.rename(path);
        try {
          if (restart) {
            await Process.start(
              path,
              const [],
              mode: ProcessStartMode.detached,
            );
          }
        } catch (_) {
          preserveBackup = true;
          await backup.rename(path);
          preserveBackup = false;
          rethrow;
        }
      } finally {
        if (!preserveBackup) await dir.delete(recursive: true);
      }
    } else {
      throw UnsupportedError('Installer does not match running platform');
    }
  });
}
