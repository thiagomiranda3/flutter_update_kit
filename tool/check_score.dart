// Check the full Pana JSON report, including platform tags hidden by the
// point total. A single supported platform can otherwise earn full points.
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  final report = jsonDecode(File(args.single).readAsStringSync()) as Map;
  final scores = report['scores'] as Map;
  final tags = (report['tags'] as List).toSet();
  final missing = {
    'platform:android',
    'platform:ios',
    'platform:linux',
    'platform:macos',
    'platform:web',
    'platform:windows',
    'is:wasm-ready',
    'is:swiftpm-plugin',
  }.difference(tags.cast<String>());
  for (final section in report['report']['sections']) {
    stdout.writeln(
      '${section["title"]} ${section["grantedPoints"]}/${section["maxPoints"]}',
    );
    if (section['grantedPoints'] != section['maxPoints']) {
      stderr.writeln(section['summary']);
    }
  }
  if (scores['grantedPoints'] != scores['maxPoints'] ||
      scores['grantedPoints'] < 160 ||
      missing.isNotEmpty) {
    stderr.writeln(
      'Full score and six supported platforms required. Missing tags $missing',
    );
    exitCode = 1;
  }
}
