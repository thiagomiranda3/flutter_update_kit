// Signed asset sets. The host owns the key allowlist and validates theme data.
/// Data-only resource overlays restricted to keys selected by the host.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

// Keep source snippets out of diagnostic events even for invalid UTF-8,
// malformed base64 and non-object JSON documents.
Map<String, dynamic> _document(Uint8List bytes) {
  try {
    final document = jsonDecode(utf8.decode(bytes));
    if (document is Map<String, dynamic>) return document;
  } on FormatException {
    throw const FormatException('Malformed overlay document');
  }
  throw const FormatException('Expected an overlay object');
}

const _workerThreshold = 50 * 1024;
typedef _Decoded = ({Map<String, Uint8List> data, String revision});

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
    final result = _parse((bytes, allowed));
    return OverlayAssets._(parent ?? rootBundle, result.data, result.revision);
  }

  /// Parses large payloads on a worker, keeping the fallback bundle local.
  static Future<OverlayAssets> decodeAsync(
    Uint8List bytes, {
    required Set<String> allowed,
    AssetBundle? parent,
  }) async {
    if (bytes.length < _workerThreshold) {
      return decode(bytes, allowed: allowed, parent: parent);
    }
    final result = await compute(_parse, (
      bytes,
      Set<String>.of(allowed),
    ), debugLabel: 'Decode update overlay');
    return OverlayAssets._(parent ?? rootBundle, result.data, result.revision);
  }

  static _Decoded _parse((Uint8List, Set<String>) input) {
    final (bytes, allowed) = input;
    final map = _document(bytes);
    if (!allowed.containsAll(map.keys)) {
      throw const FormatException('Unexpected asset keys');
    }
    if (map.values.any((value) => value is! String)) {
      throw const FormatException('Expected encoded overlay resources');
    }
    final data = <String, Uint8List>{};
    try {
      for (final entry in map.entries) {
        data[entry.key] = base64Decode(entry.value);
      }
    } on FormatException {
      throw const FormatException('Invalid overlay encoding');
    }
    return (data: data, revision: sha256.convert(bytes).toString());
  }

  /// Whether this key is overridden by the current payload.
  bool contains(String key) => _data.containsKey(key);

  Future<Map<String, dynamic>> _resource(String key) async {
    final data = await load(key);
    final bytes = Uint8List.sublistView(data);
    if (bytes.length < _workerThreshold) return _document(bytes);
    return compute(_document, bytes, debugLabel: 'Decode update resource');
  }

  /// Read plain ARB strings. Keep message interpolation and plurals in the host.
  Future<Map<String, String>> translations(
    String key,
    Set<String> labels,
  ) async {
    if (!key.endsWith('.arb')) throw ArgumentError('Expected an ARB resource');
    final document = await _resource(key);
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
    final data = await _resource(key);
    if (!allowed.containsAll(data.keys) || data.values.any((v) => v is! bool)) {
      throw const FormatException('Invalid feature flags');
    }
    return Map<String, bool>.unmodifiable(data);
  }

  /// Only the host maps a validated object into a ThemeData or app tokens.
  Future<T> theme<T>(String key, T Function(Map<String, dynamic>) parse) async {
    if (!key.endsWith('.json')) throw ArgumentError('Expected a JSON theme');
    return parse(await _resource(key));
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
  }) => boot(_assetDecoder(allowed, parent, validate));

  /// Present a validated overlay, confirm its trial on success and restore
  /// the host on presentation or confirmation failure. Wait for a healthy
  /// frame inside [present]. Keep [validate] side-effect free. See
  /// [UpdateKit.activateModule] for locking and cancellation semantics.
  Future<String?> activateAssets({
    required Set<String> allowed,
    required Future<void> Function(LoadedModule<OverlayAssets> module) present,
    required Future<void> Function() restore,
    AssetBundle? parent,
    Future<void> Function(OverlayAssets bundle)? validate,
  }) => activateModule<OverlayAssets>(
    decode: _assetDecoder(allowed, parent, validate),
    present: present,
    restore: restore,
  );

  Future<OverlayAssets> Function(Uint8List) _assetDecoder(
    Set<String> allowed,
    AssetBundle? parent,
    Future<void> Function(OverlayAssets bundle)? validate,
  ) {
    if (!overlays) throw StateError('Enable overlays for this update contract');
    final keys = Set<String>.of(allowed);
    return (bytes) async {
      final bundle = await OverlayAssets.decodeAsync(
        bytes,
        allowed: keys,
        parent: parent,
      );
      await validate?.call(bundle);
      return bundle;
    };
  }
}
