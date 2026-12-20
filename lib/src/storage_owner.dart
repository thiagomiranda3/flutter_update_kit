// A cooperating app uses one updater isolate per process. Hold the lease
// across checks, transfers, pending trials, approval and installer launch.
part of 'core.dart';

final class _StorageOwner {
  // POSIX file locks are process scoped. Guard a second session in the
  // owning isolate before opening a second descriptor for the same inode.
  static final _owners = <String>{};
  final Directory directory;
  final String _name;
  _StorageOwner(this.directory, String app)
    : _name = 'update-${sha256.convert(utf8.encode(app))}.lock';
  _StorageOwner.chunks(Directory cache)
    : directory = cache.parent,
      _name = '${p.basename(cache.path)}.lock';

  Future<void>? _acquiring;
  RandomAccessFile? _handle;
  String? _path;
  int _users = 0;
  Completer<void>? _closing;

  Future<void> _open() async {
    await directory.create(recursive: true);
    final dir = await directory.resolveSymbolicLinks();
    final path = p.join(dir, _name);
    if (!_owners.add(path)) throw const UpdateStorageBusy();
    try {
      final file = File(path);
      await _regularOrAbsent(file);
      final handle = await file.open(mode: FileMode.append);
      try {
        // Never delete a lock file. Unlinking it would let another writer
        // acquire a different inode while the old handle still owns a lock.
        await handle.lock(FileLock.exclusive);
      } on FileSystemException {
        await handle.close();
        throw const UpdateStorageBusy();
      }
      _path = path;
      _handle = handle;
    } finally {
      if (_handle == null) _owners.remove(path);
    }
  }

  Future<T> use<T>(Future<T> Function() body) async {
    if (_closing != null) throw StateError('Update storage closed');
    _users++;
    try {
      if (_handle == null) {
        final attempt = _acquiring ??= _open();
        try {
          await attempt;
        } finally {
          if (identical(attempt, _acquiring)) _acquiring = null;
        }
      }
      if (_closing != null) throw StateError('Update storage closed');
      return await body();
    } finally {
      _users--;
      if (_users == 0 && _closing != null) _closing!.complete(_release());
    }
  }

  Future<void> close() {
    if (_closing case final pending?) return pending.future;
    final done = _closing = Completer<void>();
    if (_users == 0) done.complete(_release());
    return done.future;
  }

  Future<void> _release() async {
    final handle = _handle;
    if (handle == null) return;
    try {
      await handle.close();
    } finally {
      _owners.remove(_path);
      _handle = null;
    }
  }
}
