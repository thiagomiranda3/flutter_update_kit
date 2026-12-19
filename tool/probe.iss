; CI-only installation to a private temporary directory. No shortcuts or registry entries.
[Setup]
AppName=Update Kit Probe
AppVersion=2.0.0
CreateAppDir=no
PrivilegesRequired=lowest
Uninstallable=no
OutputDir=..
OutputBaseFilename=inno
DisableStartupPrompt=yes

[Files]
Source: "..\probe.exe"; DestDir: "{tmp}"

[Run]
Filename: "{tmp}\probe.exe"; Check: RelaunchRequested; Flags: waituntilterminated

[Code]
function RelaunchRequested: Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), '/RELAUNCH') = 0 then Result := True;
end;
