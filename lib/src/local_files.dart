// Private storage is owned by the host and has one writer per contract.
// Check existing entries without following links, including after a crash.
part of 'core.dart';

Future<bool> _regularOrAbsent(File file) async {
  final type = await FileSystemEntity.type(file.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return false;
  if (type != FileSystemEntityType.file) {
    throw const FileSystemException('Expected regular update file');
  }
  return true;
}

Future<void> _requireDirectory(Directory dir) async {
  if (await FileSystemEntity.type(dir.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw const FileSystemException('Expected private update directory');
  }
}

// Retire abandoned temporary siblings without opening them for writing.
// The destination is not changed unless the replacement has been flushed.
Future<File> _replaceLocal(
  File destination,
  File pending,
  List<int> bytes,
) async {
  if (await _regularOrAbsent(pending)) await pending.delete();
  await pending.create(exclusive: true);
  await pending.writeAsBytes(bytes, flush: true);
  return pending.rename(destination.path);
}
