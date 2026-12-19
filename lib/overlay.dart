// Signed asset sets. The host owns the key allowlist and validates theme data.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

class OverlayAssets extends CachingAssetBundle {
  final AssetBundle parent;
  final Map<String, Uint8List> _data;
  final String revision;
  OverlayAssets._(this.parent, this._data, this.revision);

  static OverlayAssets decode(
    Uint8List bytes, {
    required Set<String> allowed,
    AssetBundle? parent,
  }) {
    final map = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (map.isEmpty || !allowed.containsAll(map.keys)) {
      throw const FormatException('Unexpected asset keys');
    }
    final data = {for (final e in map.entries) e.key: base64Decode(e.value)};
    return OverlayAssets._(
      parent ?? rootBundle,
      data,
      sha256.convert(bytes).toString(),
    );
  }

  @override
  Future<ByteData> load(String key) async {
    final asset = _data[key];
    if (asset == null) return parent.load(key);
    return ByteData.sublistView(asset);
  }

  Future<String> registerFont(String key) async {
    if (!_data.containsKey(key) ||
        !(key.endsWith('.ttf') || key.endsWith('.otf'))) {
      throw const FormatException('Missing overlay font');
    }
    final family = 'update-$revision-$key';
    await (FontLoader(family)..addFont(load(key))).load();
    return family;
  }
}

extension AssetUpdates on UpdateKit {
  Future<LoadedModule<OverlayAssets>?> bootAssets({
    required Set<String> allowed,
    AssetBundle? parent,
    Future<void> Function(OverlayAssets bundle)? validate,
  }) {
    if (!overlays) throw StateError('Enable overlays for this update contract');
    return boot((bytes) async {
      final bundle = OverlayAssets.decode(
        bytes,
        allowed: allowed,
        parent: parent,
      );
      await validate?.call(bundle);
      return bundle;
    });
  }
}
