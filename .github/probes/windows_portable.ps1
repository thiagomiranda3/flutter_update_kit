$ErrorActionPreference = 'Stop'
# runas inherits the pwsh parent environment. Load only modules shipped
# with this Windows PowerShell host and its .NET Framework runtime.
$env:PSModulePath = [IO.Path]::Combine($PSHOME, 'Modules')
$work = $PSScriptRoot
if ([IO.Path]::GetFileName($work) -notmatch '^inno\.[a-zA-Z0-9]{8}$' -or
    !(Test-Path "$work/launcher/bundle/bin/portable.json")) { throw 'Missing disposable fixture' }
function Invoke-Launcher {
    $output = & "$app/bin/portable.exe" @args 2>&1
    if ($LASTEXITCODE) { throw "Launcher failed ($LASTEXITCODE): $output" }
}
try {
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Expected a standard user token' }
    $env:NODE_OPTIONS = "--require=$work/fixture.cjs"
    $app = "$work/application"
    # The compiler created the source as the build user. A standard user
    # needs only read access to that distribution and owns the installed copy.
    Copy-Item -LiteralPath "$work/launcher/bundle" -Destination $app -Recurse
    if (!(Test-Path "$app/bin/portable.exe")) { throw 'Missing portable launcher copy' }
    New-Item -ItemType Directory "$app/bin/data/original" | Out-Null
    Set-Content "$app/bin/data/original/draft" 'saved' -Encoding ascii -NoNewline
    # Extract only ZIPs built by this workflow to fresh directories.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory("$work/export1/app.zip", "$app/bin/versions/1.0.0")
    Invoke-Launcher
    foreach ($v in 2..3) {
        [IO.Compression.ZipFile]::ExtractToDirectory("$work/export$v/app.zip", "$work/tree$v")
        Invoke-Launcher '--stage' "$work/tree$v" "$v.0.0" (Get-Content "$work/$v.sig")
        Invoke-Launcher
        if ($v -eq 2) {
            # The launcher has exited. Retry briefly while Windows releases handles.
            for ($attempt = 0; $attempt -lt 10; $attempt++) {
                try {
                    [IO.Directory]::Move($app, "$work/moved app")
                    break
                } catch [System.UnauthorizedAccessException], [System.IO.IOException] {
                    if ($attempt -eq 9) { throw }
                    Start-Sleep -Milliseconds 300
                }
            }
            $app = "$work/moved app"
        }
        Invoke-Launcher
    }
    $events = Get-Content "$work/events" -Raw
    if ($events -ne '122322') { throw "Unexpected launch history $events" }
    $drafts = Get-ChildItem "$app/bin/data" -Recurse -Filter draft | ForEach-Object { Get-Content $_.FullName }
    if (($drafts | Sort-Object) -join ',' -ne 'edited,failed,saved') { throw "Missing drafts $drafts" }
    $result = 'ok'
} catch {
    $result = "$_ at $($_.ScriptStackTrace)"
    if (Test-Path "$work/events") { $result += ' events: ' + (Get-Content "$work/events" -Raw) }
}
Set-Content "$work/status.tmp" $result
Move-Item "$work/status.tmp" "$work/result.txt"
