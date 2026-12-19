// Public bucket delivery only. Keep all write credentials on the publisher.
/// HTTPS manifest locations for public object storage.
library;

/// Constructs URLs for public storage without embedding credentials.
abstract final class BucketFeed {
  static final _label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  static Uri _manifest(String host, String object) {
    final segments = object.split('/');
    if (!object.endsWith('.json') ||
        segments.any(
          (s) => !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_+.-]*$').hasMatch(s),
        )) {
      throw const FormatException('Expected relative manifest key');
    }
    return Uri(scheme: 'https', host: host, pathSegments: segments);
  }

  /// Virtual-hosted public bucket in a standard commercial AWS region.
  static Uri s3({
    required String bucket,
    required String region,
    required String object,
  }) {
    if (bucket.length < 3 ||
        !_label.hasMatch(bucket) ||
        !_label.hasMatch(region)) {
      throw const FormatException('Invalid bucket or region');
    }
    return _manifest('$bucket.s3.$region.amazonaws.com', object);
  }

  /// Use a public custom domain connected to the R2 bucket.
  static Uri r2({required String domain, required String object}) {
    if (domain.length > 253 ||
        !domain.contains('.') ||
        !domain.split('.').every(_label.hasMatch)) {
      throw const FormatException('Invalid bucket hostname');
    }
    return _manifest(domain, object);
  }
}
