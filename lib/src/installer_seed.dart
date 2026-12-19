// A small locator for the installer already staged by the previous host.
// It never names an executable to start or a release eligible for activation.
part of 'core.dart';

extension _InstallerSeed on UpdateKit {
  File _locator(String version) {
    final identity = jsonEncode([app, channel, target, version]);
    final digest = sha256.convert(utf8.encode(identity));
    return File(p.join(_root.parent.path, 'seed-$digest.ref'));
  }

  Future<void> _rememberInstaller(Release release) async {
    final file = _locator(release.version);
    final record = '${p.basename(_root.path)}${_id(release)}';
    try {
      await _regularOrAbsent(file);
      await _replaceLocal(
        file,
        File('${file.path}.pending'),
        ascii.encode(record),
      );
    } on FileSystemException {
      // The signed installer and journal are already committed.
    }
  }

  Future<File?> _installerSeed(Update update, File? explicit) async {
    final asset = update.artifact!;
    if (explicit != null ||
        !reusePreviousInstaller ||
        update.kind != UpdateKind.installer ||
        (asset.blocks.isEmpty && asset.chunks.isEmpty) ||
        update.release.revoked.contains(current)) {
      return explicit;
    }
    try {
      final locator = _locator(current);
      if (!await _regularOrAbsent(locator) || await locator.length() != 128) {
        return null;
      }
      final record = await locator.readAsString(encoding: ascii);
      if (record.length != 128) return null;
      final contract = record.substring(0, 64);
      final id = record.substring(64);
      if (!_digest.hasMatch(contract) || !_digest.hasMatch(id)) return null;
      final source = Directory(p.join(_root.parent.path, contract));
      await _requireDirectory(source);
      final envelope = File(p.join(source.path, '$id.json'));
      if (!await _regularOrAbsent(envelope) ||
          await envelope.length() > _manifestLimit) {
        return null;
      }
      // Recheck the signer under the new host's trust policy. Reuse is
      // limited to bytes that match the NEW artifact's authenticated map.
      final prior = await _authenticate(await envelope.readAsString());
      final installer = prior.installer;
      if (prior.app != app ||
          prior.channel != channel ||
          prior.target != target ||
          prior.version != current ||
          _id(prior) != id ||
          installer == null) {
        return null;
      }
      final file = File(
        p.join(source.path, '$id${p.extension(installer.name)}'),
      );
      if (await _regularOrAbsent(file) &&
          await file.length() == installer.size) {
        return file;
      }
    } on FormatException {
      // An invalid locator or retired signing key is a cache miss.
    } on FileSystemException {
      // The old host may already have discarded its installer.
    }
    return null;
  }
}
