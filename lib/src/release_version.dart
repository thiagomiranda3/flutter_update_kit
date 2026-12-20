// A Flutter package can include a build suffix. The signed desktop feed
// orders releases using only the version before that suffix.
import 'package:pub_semver/pub_semver.dart';

/// Validate the complete version before stripping optional build metadata.
String releaseVersion(String installed) {
  Version.parse(installed);
  return installed.split('+').first;
}
