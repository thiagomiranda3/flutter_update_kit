# Install only products from this job on a disposable Windows runner.
$ErrorActionPreference = 'Stop'
$work = $env:KIT_INSTALL_FIXTURE
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows' -or
    $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $work -match '\s' -or
    [IO.Path]::GetDirectoryName($work) -ne [IO.Path]::GetFullPath($env:RUNNER_TEMP) -or
    [IO.Path]::GetFileName($work) -notmatch '^inno\.[a-zA-Z0-9]{8}$') {
    throw 'Expected a fresh GitHub-hosted Inno fixture'
}
$work = (Get-Item -LiteralPath $work).FullName
$root = Join-Path $work 'msi-installed'
if (Test-Path $root) { throw 'Expected a clean destination' }
$env:KIT_FRAME_DIR = (New-Item -ItemType Directory "$work/msi-editor").FullName
function Invoke-FixtureMsi([string]$operation, [int]$version) {
    # Git Bash exports forward slashes. Windows Installer needs native paths.
    $folder = Join-Path $work "msi-$version"
    $package = (Get-Item -LiteralPath (Join-Path $folder 'app.msi')).FullName
    $log = Join-Path $folder "$($operation.TrimStart('/')).log"
    $params = @($operation, $package, '/qn', '/norestart', '/l*v', $log)
    if ($operation -eq '/i') { $params += "INSTALLFOLDER=$root" }
    $process = Start-Process msiexec.exe -ArgumentList $params -PassThru
    if (!$process.WaitForExit(120000) -or $process.ExitCode -ne 0) {
        Get-Content $log -Tail 35
        throw "Windows Installer failed with $($process.ExitCode)"
    }
}
$installed = 0
try {
    foreach ($v in 1..2) {
        Invoke-FixtureMsi '/i' $v
        $installed = $v
        $expected = (Get-FileHash "$work/msi-$v/original.so").Hash
        $actual = (Get-FileHash "$root/data/app.so").Hash
        if ($actual -ne $expected) { throw 'Unexpected installed AOT image' }
        $app = Start-Process "$root/update_kit_example.exe" -PassThru
        if (!$app.WaitForExit(60000) -or $app.ExitCode -ne 0) { throw 'MSI launch failed' }
        $marker = if ($v -eq 1) { 'first-frame' } else { 'next-frame' }
        $frame = Get-Content "$env:KIT_FRAME_DIR/$marker" -Raw
        if ($frame -ne "$v.0.0") { throw 'Unexpected MSI Flutter frame' }
        Write-Host "MSI installed AOT and editor frame verified at $frame"
    }
} finally {
    if ($installed) { Invoke-FixtureMsi '/x' $installed }
}
if (Test-Path "$root/update_kit_example.exe") { throw 'MSI uninstall failed' }
