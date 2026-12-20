// Publisher-only inputs. No YAML path or arbitrary installer argument is
// interpolated into Inno Setup source.
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../preflight.dart';
import 'project_bundle.dart';

/// Extra build-time checks and optional per-user Inno Setup features.
final class WindowsPackaging {
  final Set<String> _dlls;
  final Set<String> _shortcuts;
  final List<_Requirement> _requirements;

  WindowsPackaging._(this._dlls, this._shortcuts, this._requirements);

  /// Keep prerequisites explicit, including any publisher-supplied offline
  /// redistributables. NSIS supports the DLL check alone.
  factory WindowsPackaging.parse(Object? raw, String format, String directory) {
    Never invalid() => throw const FormatException('Invalid Windows options');
    if (raw is! Map ||
        !const {'inno', 'nsis'}.contains(format) ||
        raw.keys.any(
          (key) => !const {
            'requiredDlls',
            'shortcuts',
            'prerequisites',
          }.contains(key),
        ) ||
        (format != 'inno' && raw.keys.any((k) => k != 'requiredDlls'))) {
      invalid();
    }
    Set<String> names(String key, bool Function(String) allowed) {
      if (!raw.containsKey(key)) return {};
      final items = raw[key];
      if (items is! List || items.length > 128) invalid();
      final result = <String>{};
      for (final item in items) {
        if (item is! String ||
            !allowed(item) ||
            !result.add(item.toLowerCase())) {
          invalid();
        }
      }
      return result;
    }

    final dlls = names(
      'requiredDlls',
      RegExp(
        r'^[A-Za-z0-9][A-Za-z0-9_.-]{0,120}\.dll$',
        caseSensitive: false,
      ).hasMatch,
    );
    final links = names('shortcuts', const {'desktop', 'startMenu'}.contains);
    final requirements = <_Requirement>[];
    if (raw.containsKey('prerequisites')) {
      final entries = raw['prerequisites'];
      if (entries is! Map) invalid();
      for (final entry in entries.entries) {
        final name = entry.key;
        final spec = entry.value;
        if (!const {'vcRuntime', 'webView2', 'dotnetDesktop'}.contains(name) ||
            spec is! Map ||
            spec.keys.any(
              (k) => !const {
                'version',
                'installer',
                'sha256',
                'thumbprint',
              }.contains(k),
            )) {
          invalid();
        }
        final version = spec['version'];
        if (name == 'dotnetDesktop') {
          if (version is! String ||
              !RegExp(r'^[1-9]\d?\.\d{1,2}\.\d{1,5}$').hasMatch(version)) {
            invalid();
          }
        } else if (spec.containsKey('version')) {
          invalid();
        }
        File? file;
        if (spec.containsKey('installer')) {
          final path = spec['installer'];
          if (path is! String ||
              path.contains('\x00') ||
              p.extension(path).toLowerCase() != '.exe' ||
              spec['sha256'] is! String ||
              !RegExp(r'^[0-9a-f]{64}$').hasMatch(spec['sha256']) ||
              spec['thumbprint'] is! String ||
              !RegExp(r'^[0-9a-fA-F]{40}$').hasMatch(spec['thumbprint'])) {
            invalid();
          }
          file = File(p.normalize(p.join(directory, path)));
        } else if (spec.containsKey('sha256') ||
            spec.containsKey('thumbprint')) {
          invalid();
        }
        requirements.add(
          _Requirement(name, version, file, spec['sha256'], spec['thumbprint']),
        );
      }
    }
    return WindowsPackaging._(dlls, links, requirements);
  }

  /// Inspect top-level native libraries on the staged release, including
  /// explicitly required Rust libraries. Do not execute code from the bundle.
  Future<void> checkLibraries(Directory root) async {
    final missing = {..._dlls};
    await for (final node in root.list(followLinks: false)) {
      final name = p.basename(node.path).toLowerCase();
      if (!name.endsWith('.dll')) continue;
      if (node is! File || await desktopImageTarget(node) != 'windows-x64') {
        throw const FormatException('Expected native Windows x64 DLLs');
      }
      missing.remove(name);
    }
    if (missing.isNotEmpty) {
      throw const FormatException('Missing required Windows DLL');
    }
  }

  /// Offline diagnostics check file digests only. Native trust is evaluated
  /// on a private copy immediately before compiling the setup program.
  Future<void> checkPayloads() async {
    for (final item in _requirements) {
      if (item.file case final File file) await item.check(file);
    }
  }

  /// Only include trusted payloads as temporary files outside the app tree.
  Future<String> stagePayloads(Directory work) async {
    final files = StringBuffer();
    for (final item in _requirements) {
      final source = item.file;
      if (source == null) continue;
      await item.check(source);
      final staged = await source.copy(p.join(work.path, item.executable));
      await item.check(staged);
      if (!await windowsDistributionTrust(staged, item.pin!)) {
        throw const FormatException('Untrusted Windows prerequisite');
      }
      files.writeln('Source: "${item.executable}"; Flags: dontcopy');
    }
    return files.toString();
  }

  /// Fixed link names and locations. Preserve pre-existing user links.
  String icons(String app, String runner) {
    if (_shortcuts.isEmpty) return '';
    final icons = StringBuffer('[Icons]\n');
    for (final link in _shortcuts) {
      final folder = link == 'desktop' ? '{userdesktop}' : '{userprograms}';
      icons.writeln(
        'Name: "$folder\\$app"; Filename: "{app}\\$runner"; '
        'WorkingDir: "{app}"; Check: not FileExists(ExpandConstant(\'$folder\\$app.lnk\'))',
      );
    }
    return icons.toString();
  }

  /// Missing requirements block file replacement. A bundled installer needs
  /// fresh approval even when the application update has already been accepted.
  String get preparation {
    if (_requirements.isEmpty) return '';
    return '''
${_requirements.map((r) => r.detect).join('\n')}
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Status: Integer;
  Path: String;
begin
${_requirements.map((r) => r.prepare).join('\n')}
  Result := '';
end;
''';
  }
}

final class _Requirement {
  final String name;
  final String? version;
  final File? file;
  final String? digest;
  final String? pin;
  _Requirement(this.name, this.version, this.file, this.digest, this.pin);

  String get executable => 'kit-$name.exe';

  Future<void> check(File candidate) async {
    if (await FileSystemEntity.type(candidate.path, followLinks: false) !=
            FileSystemEntityType.file ||
        (await sha256.bind(candidate.openRead()).single).toString() != digest) {
      throw const FormatException('Missing or damaged Windows prerequisite');
    }
  }

  String get detect => switch (name) {
    'vcRuntime' =>
      r'''
function HasvcRuntime: Boolean;
var
  Installed: Cardinal;
begin
  Result := RegQueryDWordValue(HKLM64, 'SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64', 'Installed', Installed) and (Installed = 1);
end;
''',
    'webView2' =>
      r'''
function HaswebView2: Boolean;
const
  Key = 'Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}';
var
  V: String;
begin
  Result := RegQueryStringValue(HKLM32, Key, 'pv', V) and (V <> '') and (V <> '0.0.0.0');
  if not Result then
    Result := RegQueryStringValue(HKCU, Key, 'pv', V) and (V <> '') and (V <> '0.0.0.0');
end;
''',
    _ =>
      '''
function HasdotnetDesktop: Boolean;
begin
  Result := FileExists(ExpandConstant('{commonpf64}\\dotnet\\shared\\Microsoft.WindowsDesktop.App\\$version\\PresentationFramework.dll'));
end;
''',
  };

  String get prepare {
    final label = switch (name) {
      'vcRuntime' => 'Microsoft Visual C++ v14 Redistributable x64',
      'webView2' => 'Microsoft Edge WebView2 Runtime',
      _ => 'Microsoft .NET Desktop Runtime $version x64',
    };
    final args = name == 'webView2' ? '/install' : '/install /norestart';
    final install = file == null
        ? '    Exit;'
        : '''
    if SuppressibleMsgBox('Install the bundled $label now?', mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) <> IDYES then Exit;
    ExtractTemporaryFile('$executable');
    Path := ExpandConstant('{tmp}\\$executable');
    if CompareText(GetSHA256OfFile(Path), '$digest') <> 0 then Exit;
    if not ShellExec('', Path, '$args', ExpandConstant('{tmp}'), SW_SHOWNORMAL, ewWaitUntilTerminated, Status) then Exit;
    if (Status <> 0) or (not Has$name) then Exit;''';
    return '''
  if not Has$name then begin
    Result := 'Install $label and retry setup.';
$install
  end;''';
  }
}
