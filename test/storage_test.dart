// Ensure the publisher cannot change a trusted origin with a manifest key.
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/storage.dart';

void main() {
  test(
    'S3 and R2 resolve artifacts next to the manifest and reject traversal',
    () {
      final s3 = BucketFeed.s3(
        bucket: 'my-updates',
        region: 'us-east-2',
        object: 'beta/linux.json',
      );
      expect(
        s3.resolve('app.AppImage').toString(),
        'https://my-updates.s3.us-east-2.amazonaws.com/beta/app.AppImage',
      );
      final r2 = BucketFeed.r2(
        domain: 'updates.example.org',
        object: 'stable/windows.json',
      );
      expect(
        r2.resolve('app.exe').toString(),
        'https://updates.example.org/stable/app.exe',
      );
      for (final obj in [
        '../traversal.json',
        '/etc/file.json',
        'https://remote.example/feed.json',
        'a/%2e%2e/app.json',
      ]) {
        expect(
          () => BucketFeed.r2(domain: 'updates.example.org', object: obj),
          throwsFormatException,
        );
      }
    },
  );
}
