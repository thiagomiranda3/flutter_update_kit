# Disposable Windows CI only. Keep the machine certificate stores untouched.
param([switch]$Portable)
$ErrorActionPreference = 'Stop'
$work = $env:KIT_INSTALL_FIXTURE
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows' -or
    $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $work -match '\s' -or
    [IO.Path]::GetDirectoryName($work) -ne [IO.Path]::GetFullPath($env:RUNNER_TEMP) -or
    [IO.Path]::GetFileName($work) -notmatch '^inno\.[a-zA-Z0-9]{8}$') {
    throw 'Expected a fresh GitHub-hosted Inno fixture'
}
$sdk = @('pub','global','run','fvm:main','dart')
$node = (Get-Command node.exe -CommandType Application | Select-Object -First 1).Source
$signature = Get-AuthenticodeSignature -LiteralPath $node
if ($signature.Status -ne 'Valid') { throw 'Expected a signed Node.js runner' }
$pin = $signature.SignerCertificate.Thumbprint
$hash = (Get-FileHash $node -Algorithm SHA256).Hash.ToLowerInvariant()
$public = ((Get-Content "$work/public" | Where-Object { $_ -match '^Public key: ' }) -replace '^Public key: ', '').Trim()
$project = Get-Content -Raw example/update_kit.yaml
Copy-Item "$PSScriptRoot/windows_fixture.cjs" "$work/fixture.cjs" -Force
if (!$Portable) {
    $probe = "$work/kit-dotnetDesktop.exe"
    Copy-Item $node $probe
    $copied = Get-AuthenticodeSignature -LiteralPath $probe
    if ($copied.Status -ne 'Valid' -or $copied.SignerCertificate.Thumbprint -ne $pin) {
        throw 'Staged Node.js signature did not match the installed binary'
    }
    $env:KIT_CHECK_PATH = $probe
    $env:KIT_EXPECTED_PIN = $pin
    & "$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe" -NoProfile -NonInteractive -Command '
        $env:PSModulePath = Join-Path $PSHOME Modules
        $s = Get-AuthenticodeSignature -LiteralPath $env:KIT_CHECK_PATH
        if ($s.Status -ne 0 -or $s.SignerCertificate.Thumbprint -ne $env:KIT_EXPECTED_PIN) { exit 1 }
    '
    if ($LASTEXITCODE) { throw 'Windows PowerShell could not verify staged Node.js' }
    Remove-Item Env:KIT_CHECK_PATH, Env:KIT_EXPECTED_PIN
    Write-Host 'Both PowerShell hosts verified the copied prerequisite'

    # The uninstalled version cannot be satisfied on this image. Silent Inno
    # must reject setup in PrepareToInstall (7), even with a valid offline payload.
    foreach ($case in 'missing','decline') {
        $out = "$work/$case"
        $yaml = "example/$case.yaml"
        $spec = "dotnetDesktop: {version: '99.0.12345'}"
        if ($case -eq 'decline') {
            $spec = "dotnetDesktop: {version: '99.0.12345', installer: '$node', sha256: '$hash', thumbprint: '$pin'}"
        }
        $project -replace '(?m)^  autoMapFrom: .+','' -replace '(?m)^  out: .+', "  out: '$out'" -replace 'versionedAssets: true', 'versionedAssets: false' -replace 'vcRuntime: \{\}', $spec |
            Set-Content $yaml -Encoding utf8NoBOM
        Get-Content "$work/seed" | & dart @sdk "$work/publisher.dill" release windows-x64 $yaml
        if ($LASTEXITCODE) { throw "Failed to package $case" }
        $env:NODE_OPTIONS = "--require=$work/fixture.cjs"
        try {
            $setup = Start-Process "$out/update_kit_example-setup.exe" -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART',"/DIR=$out/app","/LOG=$out/setup.log" -PassThru
            if (!$setup.WaitForExit(90000) -or $setup.ExitCode -ne 7 -or
                (Test-Path "$out/app/update_kit_example.exe") -or (Test-Path "$work/events")) {
                Get-Content "$out/setup.log" -Tail 30
                throw "Unexpected prerequisite result for $case ($($setup.ExitCode))"
            }
        } finally {
            Remove-Item Env:NODE_OPTIONS
        }
    }

    Write-Host 'Missing dependency and declined offline installer left no application'
    return
}

# Package a native Authenticode-signed test runner and seal each ZIP tree.
& dart @sdk build cli --target=tool/portable.dart "--output=$work/launcher"
if ($LASTEXITCODE) { throw 'Launcher compilation failed' }
$bundle = 'example/build/windows/x64/runner/Release'
$tree = "$work/source"
New-Item -ItemType Directory "$tree/data/flutter_assets/assets" | Out-Null
Copy-Item "$bundle/flutter_windows.dll" $tree
Copy-Item "$bundle/data/app.so" "$tree/data/app.so"
Copy-Item "$bundle/data/flutter_assets/assets/update_kit.json" "$tree/data/flutter_assets/assets"
Copy-Item $node "$tree/node.exe"
foreach ($v in 1..3) {
    Set-Content "$tree/version.txt" $v -Encoding ascii -NoNewline
    & dart @sdk run bin/update_kit.dart export windows-zip $tree "$work/export$v" example/update_kit.yaml node.exe
    if ($LASTEXITCODE) { throw "Failed to export ZIP $v" }
    $seal = Get-Content "$work/seed" | & dart @sdk "$work/publisher.dill" seal $tree example.desktop "$v.0.0" node.exe
    if ($LASTEXITCODE -or $seal -notmatch '^[a-zA-Z0-9+/]{86}==$') { throw "Failed to seal $v" }
    Set-Content "$work/$v.sig" $seal -Encoding ascii
}
@{
    app = 'example.desktop'; entry = 'node.exe'; version = '1.0.0'
    signature = Get-Content "$work/1.sig"; publicKey = $public; certificate = $pin
} | ConvertTo-Json | Set-Content "$work/launcher/bundle/bin/portable.json" -Encoding utf8NoBOM

# Run the entire extraction, relocation and recovery under a restricted token.
Copy-Item "$PSScriptRoot/windows_portable.ps1" "$work/user.ps1"
& runas.exe /trustlevel:0x20000 "powershell.exe -NoProfile -NonInteractive -File $work/user.ps1"
if ($LASTEXITCODE) { throw 'Could not start restricted PowerShell' }
for ($i = 0; $i -lt 240; $i++) {
    if (Test-Path "$work/result.txt") {
        $result = Get-Content "$work/result.txt" -Raw
        if ($result.Trim() -ne 'ok') { throw $result }
        Write-Host 'Restricted portable launch, upgrade, relocation and recovery passed'
        return
    }
    Start-Sleep -Seconds 1
}
throw 'Restricted launch timed out'
