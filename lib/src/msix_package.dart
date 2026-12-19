// Read one Windows application manifest in memory. The publisher here is
// a declaration. Signature verification remains an independent check.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package_query.dart';

/// Declared identity of an executable MSIX package with a Windows 10
/// foundation manifest. Version uses the four-component Windows form.
typedef MsixPackageIdentity = ({
  String name,
  String publisher,
  String version,
  String architecture,
});

/// Parse four UTF-8 values encoded independently to avoid relying on
/// the system console's code page for non-ASCII certificate subjects.
MsixPackageIdentity? parseMsixIdentity(String wire) {
  if (wire.length > 4096) return null;
  final fields = wire.split(':');
  if (fields.length != 4) return null;
  try {
    String field(String value) {
      final bytes = base64Decode(value);
      if (base64Encode(bytes) != value) throw const FormatException();
      return utf8.decode(bytes);
    }

    final name = field(fields[0]);
    final publisher = field(fields[1]);
    final version = field(fields[2]);
    final architecture = field(fields[3]);
    if (!RegExp(r'^[A-Za-z0-9.-]{3,50}$').hasMatch(name) ||
        publisher.trim().isEmpty ||
        publisher.contains(RegExp(r'[\x00-\x1f\x7f]')) ||
        !{
          'x86',
          'x64',
          'arm',
          'arm64',
          'x86a64',
          'neutral',
        }.contains(architecture)) {
      return null;
    }
    final parts = version.split('.');
    if (parts.length != 4 ||
        parts.any(
          (value) =>
              !RegExp(r'^[0-9]{1,5}$').hasMatch(value) ||
              int.parse(value) > 65535,
        )) {
      return null;
    }
    return (
      name: name,
      publisher: publisher,
      version: version,
      architecture: architecture,
    );
  } on FormatException {
    return null;
  }
}

// Fixed script for Windows PowerShell 5.1. The file path is supplied only
// through the environment. Never expand user paths as patterns or commands.
const _readIdentity = r'''
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead($env:KIT_CHECK_PATH)
try {
  $entries = @($zip.Entries | Where-Object { $_.FullName -ieq 'AppxManifest.xml' })
  if ($entries.Count -ne 1 -or $entries[0].FullName -cne 'AppxManifest.xml') { exit 1 }
  $entry = $entries[0]
  if ($entry.Length -le 0 -or $entry.Length -gt 1048576) { exit 1 }
  $settings = [Xml.XmlReaderSettings]::new()
  $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
  $settings.XmlResolver = $null
  $settings.MaxCharactersInDocument = 1048576
  $inputStream = $entry.Open()
  try {
    $reader = [Xml.XmlReader]::Create($inputStream, $settings)
    try {
      $doc = [Xml.XmlDocument]::new()
      $doc.XmlResolver = $null
      $doc.Load($reader)
    } finally { $reader.Dispose() }
  } finally { $inputStream.Dispose() }
  $ns = [Xml.XmlNamespaceManager]::new($doc.NameTable)
  $ns.AddNamespace('m','http://schemas.microsoft.com/appx/manifest/foundation/windows10')
  $items = $doc.SelectNodes('/m:Package/m:Identity', $ns)
  if ($items.Count -ne 1) { exit 1 }
  $identity = $items.Item(0)
  if ($identity.GetAttribute('ResourceId').Length -gt 0) { exit 1 }
  $values = foreach ($key in 'Name','Publisher','Version','ProcessorArchitecture') {
    [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($identity.GetAttribute($key)))
  }
  [Console]::Out.Write(($values -join ':'))
} finally { $zip.Dispose() }
''';

/// Read a single local MSIX's declared identity after authenticating
/// the signed feed and payload. Does not install or extract the package.
/// Use windowsDistributionTrust separately to verify the certificate.
/// Missing tools, unsupported or malformed manifests, resource packages,
/// excessive output and a 15-second timeout return null.
Future<MsixPackageIdentity?> msixPackageIdentity(File package) async {
  if (!Platform.isWindows) throw UnsupportedError('Requires Windows');
  final system = Platform.environment['SystemRoot'];
  final path = package.absolute.path;
  if (system == null || p.extension(path).toLowerCase() != '.msix') return null;
  try {
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final output = await queryPackage(
      p.join(system, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
      const ['-NoProfile', '-NonInteractive', '-Command', _readIdentity],
      environment: {'KIT_CHECK_PATH': path},
    );
    if (output == null) return null;
    return parseMsixIdentity(ascii.decode(output));
  } on IOException {
    return null;
  } on FormatException {
    return null;
  }
}
