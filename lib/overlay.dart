// Signed asset sets. The host owns the key allowlist and validates theme data.
/// Data-only resource overlays restricted to keys selected by the host.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

/// A decoded overlay that falls back to the original bundle for missing keys.
class OverlayAssets extends CachingAssetBundle {
  /// Fallback for resources outside the overlay.
  final AssetBundle parent;
  final Map<String, Uint8List> _data;

  /// SHA-256 of the encoded overlay for distinguishing revisions.
  final String revision;
  OverlayAssets._(this.parent, this._data, this.revision);

  /// Parses a verified JSON payload and rejects unexpected asset keys.
  static OverlayAssets decode(
    Uint8List bytes, {
    required Set<String> allowed,
    AssetBundle? parent,
  }) {
    final map = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (!allowed.containsAll(map.keys)) {
      throw const FormatException('Unexpected asset keys');
    }
    final data = {for (final e in map.entries) e.key: base64Decode(e.value)};
    return OverlayAssets._(
      parent ?? rootBundle,
      data,
      sha256.convert(bytes).toString(),
    );
  }

  /// Whether this key is overridden by the current payload.
  bool contains(String key) => _data.containsKey(key);

  /// Read plain ARB strings. Keep message interpolation and plurals in the host.
  Future<Map<String, String>> translations(
    String key,
    Set<String> labels,
  ) async {
    if (!key.endsWith('.arb')) throw ArgumentError('Expected an ARB resource');
    final document = jsonDecode(await loadString(key)) as Map<String, dynamic>;
    final result = <String, String>{};
    for (final name in labels) {
      final value = document[name];
      if (value is! String || value.length > 4096) {
        throw FormatException('Invalid label $name');
      }
      result[name] = value;
    }
    return Map.unmodifiable(result);
  }

  /// Decodes only host-defined boolean switches. Unknown names fail validation.
  Future<Map<String, bool>> flags(String key, Set<String> allowed) async {
    if (!key.endsWith('.json')) throw ArgumentError('Expected JSON flags');
    final data = jsonDecode(await loadString(key)) as Map<String, dynamic>;
    if (!allowed.containsAll(data.keys) || data.values.any((v) => v is! bool)) {
      throw const FormatException('Invalid feature flags');
    }
    return Map<String, bool>.unmodifiable(data);
  }

  /// Only the host maps a validated object into a ThemeData or app tokens.
  Future<T> theme<T>(String key, T Function(Map<String, dynamic>) parse) async {
    if (!key.endsWith('.json')) throw ArgumentError('Expected a JSON theme');
    return parse(jsonDecode(await loadString(key)) as Map<String, dynamic>);
  }

  @override
  Future<ByteData> load(String key) async {
    final asset = _data[key];
    if (asset == null) return parent.load(key);
    return ByteData.sublistView(asset.asUnmodifiableView());
  }

  /// Loads an included TTF or OTF and returns a revision-specific family name.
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

/// Trial startup for signed resource overlays.
extension AssetUpdates on UpdateKit {
  /// Loads a verified overlay and runs host validation before exposing it.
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
