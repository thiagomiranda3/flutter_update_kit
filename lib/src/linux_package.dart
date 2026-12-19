// Query only the control record of a previously authenticated DEB or RPM.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Local package identity. Version includes a nonzero RPM epoch and release
/// or the complete Debian version. Architecture uses the native package name.
typedef LinuxPackageIdentity = ({
  String name,
  String version,
  String architecture,
});

/// Parse the exact output requested by [linuxPackageIdentity].
LinuxPackageIdentity? parsePackageIdentity(String output, {required bool rpm}) {
  if (!output.endsWith('\n') || output.length > 4096) return null;
  final fields = output.substring(0, output.length - 1).split('\t');
  if (fields.length != (rpm ? 4 : 3) ||
      fields.any(
        (value) =>
            value.isEmpty ||
            value.contains(RegExp(r'[^!-~]')) ||
            value == '(none)',
      )) {
    return null;
  }
  var version = fields[1];
  if (rpm) {
    final epoch = fields.last;
    if (!RegExp(r'^(0|[1-9][0-9]*)$').hasMatch(epoch)) return null;
    if (epoch != '0') version = '$epoch:$version';
  }
  return (name: fields.first, version: version, architecture: fields[2]);
}

/// Read a verified package's declared identity before desktop handoff.
///
/// Call in an installer trust callback after verifying the signed feed and
/// file. Metadata alone does not authenticate a package. Returns null for
/// unsupported files, missing tools, malformed responses and timeouts.
/// Uses /usr/bin/dpkg-deb or /usr/bin/rpm on Linux. Does not install files.
Future<LinuxPackageIdentity?> linuxPackageIdentity(File package) async {
  if (!Platform.isLinux) throw UnsupportedError('Requires Linux');
  final path = package.absolute.path;
  final extension = p.extension(path);
  if (extension != '.rpm' && extension != '.deb') return null;
  final rpm = extension == '.rpm';
  // rpm may expand patterns before querying. Only inspect a literal path.
  if (rpm && path.contains(RegExp(r'[?*\[\]{}\\]'))) return null;
  try {
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final query = await Process.start(
      rpm ? '/usr/bin/rpm' : '/usr/bin/dpkg-deb',
      rpm
          ? [
              '--query',
              '--package',
              '--nomanifest',
              '--queryformat',
              r'%{NAME}\t%{VERSION}-%{RELEASE}\t%{ARCH}\t%{EPOCHNUM}\n',
              path,
            ]
          : [
              '--show',
              r'--showformat=${Package}\t${Version}\t${Architecture}\n',
              path,
            ],
      environment: {'LC_ALL': 'C'},
    );
    var finished = false;
    final exit = query.exitCode.whenComplete(() => finished = true);
    void stop() {
      if (!finished) query.kill(ProcessSignal.sigkill);
    }

    final timer = Timer(const Duration(seconds: 15), stop);
    final output = <int>[];
    try {
      await Future.wait<void>([
        query.stdin.close(),
        query.stderr.drain<void>(),
        query.stdout.forEach((bytes) {
          if (output.length + bytes.length > 4096) {
            stop();
            throw const FormatException('Oversized package metadata');
          }
          output.addAll(bytes);
        }),
      ]);
      if (await exit != 0) return null;
      return parsePackageIdentity(ascii.decode(output), rpm: rpm);
    } finally {
      timer.cancel();
      stop();
      await exit;
    }
  } on IOException {
    return null;
  } on FormatException {
    return null;
  }
}
