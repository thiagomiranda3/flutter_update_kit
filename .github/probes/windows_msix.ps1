# Disposable hosted VM only. Trust this one code-signing leaf for this test.
param([switch]$DialogOnly)
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_ACTIONS -ne 'true' -or
    $env:RUNNER_OS -ne 'Windows' -or $env:KIT_FORMAT -ne 'inno') {
    throw 'Requires a disposable GitHub Windows runner'
}
$ui = Get-AppxPackage -Name Microsoft.DesktopAppInstaller
Write-Host "App Installer registered: $([bool]$ui), interactive: $([Environment]::UserInteractive), session: $((Get-Process -Id $PID).SessionId)"
if ($DialogOnly) {
    if ($env:GITHUB_EVENT_NAME -ne 'workflow_dispatch') { throw 'Require a manual run' }
    $name = 'inno.' + [Guid]::NewGuid().ToString('N').Substring(0,8)
    $env:KIT_INSTALL_FIXTURE = (New-Item -ItemType Directory (Join-Path $env:RUNNER_TEMP $name)).FullName
    foreach ($version in 1..2) {
        & ./tool/verify_windows_trust.ps1 -DialogFixture -Revision $version -FixtureOutput "$env:KIT_INSTALL_FIXTURE/fixture-$version.msix"
    }
}
$work = (Get-Item -LiteralPath $env:KIT_INSTALL_FIXTURE).FullName
if ([IO.Path]::GetDirectoryName($work) -ne [IO.Path]::GetFullPath($env:RUNNER_TEMP) -or
    [IO.Path]::GetFileName($work) -notmatch '^inno\.[a-zA-Z0-9]{8}$' -or
    (Get-AppxPackage -Name 'example.desktop')) { throw 'Expected fresh installer fixture' }
$sdk = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" |
    Sort-Object FullName -Descending | Select-Object -First 1
if (!$sdk) { throw 'Missing Windows SDK' }
$env:KIT_FRAME_DIR = (New-Item -ItemType Directory "$work/msix-editor").FullName
$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=Kit Fixture' -HashAlgorithm SHA256 `
    -CertStoreLocation Cert:\CurrentUser\My -KeyExportPolicy NonExportable -NotAfter (Get-Date).AddHours(2)
$id = $cert.Thumbprint
$leaf = "Cert:\LocalMachine\TrustedPeople\$id"
try {
    $public = Export-Certificate -Cert $cert -FilePath "$work/fixture.cer"
    Import-Certificate -FilePath $public.FullName -CertStoreLocation Cert:\LocalMachine\TrustedPeople | Out-Null
    foreach ($v in 1..2) {
        $package = "$work/fixture-$v.msix"
        & $sdk.FullName sign /fd SHA256 /sha1 $id $package
        if ($LASTEXITCODE) { throw 'MSIX signing failed' }
        & $sdk.FullName verify /pa $package
        if ($LASTEXITCODE) { throw 'MSIX verification failed' }
        if ($v -eq 2 -and $env:GITHUB_EVENT_NAME -eq 'workflow_dispatch') {
            . "$PSScriptRoot/msix_dialog.ps1"
            Invoke-FixtureUpgrade -Package $package -Thumbprint $id
        } else {
            Add-AppxPackage -Path $package
        }
        # Explorer hands off asynchronously. Registration may list the
        # new version before deployment and removal of the old one finish.
        $until = [DateTime]::UtcNow.AddSeconds(60)
        $confirmed = 0
        $last = ''
        do {
            $records = @(Get-AppxPackage -Name 'example.desktop')
            $state = ($records | ForEach-Object { "$($_.Version) $($_.Publisher) $($_.Status)" }) -join ', '
            if ($state -ne $last) {
                Write-Host "MSIX registration: $state"
                $last = $state
            }
            if ($records.Count -eq 1 -and $records[0].Version -eq "$v.0.0.0" -and
                $records[0].Publisher -eq $cert.Subject -and $records[0].Status -eq 'Ok' -and
                $records[0].InstallLocation -and (Test-Path -LiteralPath $records[0].InstallLocation)) {
                $confirmed++
                if ($confirmed -eq 2) { break }
            } else {
                $confirmed = 0
            }
            Start-Sleep -Milliseconds 750
        } while ([DateTime]::UtcNow -lt $until)
        if ($confirmed -ne 2) { throw "Unexpected installed package: $state" }
        $app = $records[0]
        if ($DialogOnly) {
            Write-Host "Verified installed MSIX $v.0.0.0, publisher and status"
            continue
        }
        $root = $app.InstallLocation
        if ((Get-FileHash "$root/data/app.so").Hash -ne (Get-FileHash "$work/code-$v.so").Hash) {
            throw 'Wrong installed AOT'
        }
        $process = Start-Process "$root/update_kit_example.exe" -PassThru
        if (!$process.WaitForExit(60000) -or $process.ExitCode -ne 0) { throw 'MSIX app failed' }
        $marker = if ($v -eq 1) { 'first-frame' } else { 'next-frame' }
        if ((Get-Content "$env:KIT_FRAME_DIR/$marker" -Raw) -ne "$v.0.0") { throw 'Wrong editor state' }
        Write-Host "Verified installed MSIX $v.0.0.0, AOT and editor"
    }
} finally {
    try {
        Get-AppxPackage -Name 'example.desktop' | Where-Object Publisher -eq $cert.Subject | Remove-AppxPackage
    } finally {
        if (Test-Path $leaf) { Remove-Item $leaf }
        Remove-Item "Cert:\CurrentUser\My\$id" -DeleteKey
    }
}
