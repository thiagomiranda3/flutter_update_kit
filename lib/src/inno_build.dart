// Publisher-only Inno Setup packaging for per-user Flutter installs.
import 'dart:io';

import 'package:path/path.dart' as p;

import 'desktop_config.dart';
import 'project_bundle.dart';
import 'release_version.dart';

bool _simpleName(String value) =>
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{0,99}$').hasMatch(value) &&
    !value.endsWith('.') &&
    !value.contains('..') &&
    !RegExp(
      r'^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])($|\.)',
      caseSensitive: false,
    ).hasMatch(value);

/// Generate a fixed script in a fresh, private workspace. Neither the
/// location of the original bundle nor the output path enters the script.
Future<File> prepareInno({
  required DesktopConfig config,
  required Directory bundle,
  required String runner,
  required Directory work,
}) async {
  if (config.target != 'windows-x64' ||
      !_simpleName(config.app) ||
      !_simpleName(runner) ||
      !runner.endsWith('.exe')) {
    throw const FormatException(
      'Expected simple Windows x64 app and runner names',
    );
  }
  final payload = await Directory(p.join(work.path, 'payload')).create();
  await stageDesktopBundle(config, bundle, runner, payload);
  final code = File(p.join(payload.path, 'data', 'app.so'));
  if (!await code.exists() || await code.length() == 0) {
    throw const FormatException('Missing Windows release AOT code');
  }
  return File(p.join(work.path, 'setup.iss')).writeAsString('''
[Setup]
AppId=${config.app}
AppName=${config.app}
AppVersion=${releaseVersion(config.version)}
ArchitecturesAllowed=x64compatible
DefaultDirName={localappdata}\\Programs\\${config.app}
PrivilegesRequired=lowest
DisableStartupPrompt=yes
RestartApplications=no
OutputDir=..
OutputBaseFilename=${p.basenameWithoutExtension(runner)}-setup

[Files]
Source: "payload\\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Run]
Filename: "{app}\\$runner"; WorkingDir: "{app}"; Check: RelaunchRequested; Flags: nowait

[Code]
function RelaunchRequested: Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), '/RELAUNCH') = 0 then Result := True;
end;
''', flush: true);
}

/// Compile locally with an explicit Inno Setup 6.3+ compiler. The setup
/// executable is separate from the x64 runner and may itself be 32-bit.
Future<File> buildInno({
  required DesktopConfig config,
  required Directory bundle,
  required String runner,
  required File compiler,
  required Directory output,
}) async {
  if (!Platform.isWindows) {
    throw UnsupportedError('Build Inno packages on Windows');
  }
  if (!compiler.isAbsolute ||
      p.basename(compiler.path).toLowerCase() != 'iscc.exe' ||
      await FileSystemEntity.type(compiler.path, followLinks: false) !=
          FileSystemEntityType.file) {
    throw const FormatException('Use an absolute path to ISCC.exe');
  }
  final work = await output.createTemp('.packaging-');
  try {
    final script = await prepareInno(
      config: config,
      bundle: bundle,
      runner: runner,
      work: work,
    );
    final system = Platform.environment['SystemRoot']!;
    await runPackager(
      compiler.path,
      ['/Q', p.basename(script.path)],
      work,
      {
        'SystemRoot': system,
        'WINDIR': system,
        'PATH': p.join(system, 'System32'),
        'TEMP': work.absolute.path,
        'TMP': work.absolute.path,
      },
    );
    final setup = File(
      p.join(output.path, '${p.basenameWithoutExtension(runner)}-setup.exe'),
    );
    if (await FileSystemEntity.type(setup.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await setup.length() < 64) {
      throw const FormatException('Missing installer executable');
    }
    final header = await setup
        .openRead(0, 2)
        .expand((bytes) => bytes)
        .join(',');
    if (header != '77,90') {
      throw const FormatException('Invalid installer executable');
    }
    return setup;
  } finally {
    await work.delete(recursive: true);
  }
}
