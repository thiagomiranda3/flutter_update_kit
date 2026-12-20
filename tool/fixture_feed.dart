// In-memory release host used by the desktop installer fixtures.
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

class FixtureFeed {
  final List<int> payload;
  late final MockClient client;
  int transferred = 0;
  static Future<FixtureFeed> open(String next, String app) async {
    final payload = await File(p.join(next, app)).readAsBytes();
    final manifest = await File(p.join(next, 'update.json')).readAsString();
    return FixtureFeed._(payload, manifest, app);
  }

  FixtureFeed._(this.payload, String manifest, String app) {
    client = MockClient((r) async {
      if (r.url.path == '/update.json') return http.Response(manifest, 200);
      if (r.url.path != '/$app') {
        throw StateError('Unexpected file');
      }
      final range = r.headers['Range'];
      if (range == null) {
        transferred += payload.length;
        return http.Response.bytes(payload, 200);
      }
      final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
      final start = int.parse(match[1]!);
      final end = int.parse(match[2]!);
      transferred += end - start + 1;
      return http.Response.bytes(
        payload.sublist(start, end + 1),
        206,
        headers: {'content-range': 'bytes $start-$end/${payload.length}'},
      );
    });
  }
}
