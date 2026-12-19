// Short-lived URLs are request-scoped. Do not store them in offers,
// journals or events. The gateway remains responsible for authorization.
part of 'core.dart';

extension _PrivateAssets on UpdateKit {
  Future<Uri> _signedGet(
    Uri object,
    Future<Uri> Function(Uri, Map<String, String>) signer,
    Map<String, String> headers,
    Completer<void> abort,
  ) async {
    final Uri signed;
    try {
      signed = await Future.any<Uri>([
        signer(object, Map.unmodifiable(headers)),
        abort.future.then((_) => throw http.RequestAbortedException(object)),
      ]).timeout(timeout);
    } on Object catch (error) {
      _assetError(error, object);
    }
    if (abort.isCompleted) throw http.RequestAbortedException(object);
    final segments = object.pathSegments;
    final List<String> actual;
    try {
      actual = signed.pathSegments;
    } on FormatException {
      throw const FormatException('Invalid temporary asset path');
    }
    // SDKs may escape a literal '+' in an asset name as '%2B'.
    _require(
      signed.scheme == 'https' &&
          signed.host == object.host &&
          signed.port == object.port &&
          signed.userInfo.isEmpty &&
          !signed.hasFragment &&
          signed.query.isNotEmpty &&
          actual.length == segments.length &&
          segments.asMap().entries.every((e) => actual[e.key] == e.value),
      'Invalid temporary asset URL',
    );
    return signed;
  }
}

// A temporary CDN URL can authorize a private download. Keep the original
// object location and error category, never the redirect or adapter message.
Never _assetError(Object error, Uri origin) {
  if (error is http.RequestAbortedException) {
    throw http.RequestAbortedException(origin);
  }
  if (error is TimeoutException) {
    throw TimeoutException('Private asset timed out', error.duration);
  }
  if (error is http.ClientException || error is SocketException) {
    throw http.ClientException('Private asset transfer failed', origin);
  }
  throw HttpException('Private asset unavailable', uri: origin);
}
