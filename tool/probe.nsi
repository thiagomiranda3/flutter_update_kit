; CI-only NSIS installer. Only a temporary probe is extracted.
!include "FileFunc.nsh"
Name "Update Kit Probe"
OutFile "..\nsis.exe"
RequestExecutionLevel user
Section
  InitPluginsDir
  SetOutPath "$PLUGINSDIR"
  File "..\probe.exe"
  ${GetParameters} $0
  ${GetOptions} $0 "--force-run" $1
  IfErrors done
  ExecWait '"$PLUGINSDIR\probe.exe"'
  done:
SectionEnd
