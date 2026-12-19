# Build an unsigned MSIX from the inert CI probe without touching certificate stores.
$ErrorActionPreference = 'Stop'
$sdkRoot = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
$sdk = Get-ChildItem -LiteralPath $sdkRoot -Directory |
    Where-Object { Test-Path (Join-Path $_.FullName 'x64\makeappx.exe') } |
    Sort-Object Name -Descending | Select-Object -First 1
if (!$sdk) { throw 'Windows SDK not found' }
$builder = Join-Path $sdk.FullName 'x64\makeappx.exe'
$signedTool = $null
foreach ($name in 'makeappx.exe', 'signtool.exe', 'makepri.exe') {
    $candidate = Join-Path $sdk.FullName "x64\$name"
    if (!(Test-Path -LiteralPath $candidate)) { continue }
    $signature = Get-AuthenticodeSignature -LiteralPath $candidate
    if ($signature.Status -eq 'Valid') {
        $signedTool = $candidate
        $thumbprint = $signature.SignerCertificate.Thumbprint
        break
    }
}
if (!$signedTool) { throw 'Expected a signed Windows SDK tool' }
$work = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP "kit-msix-$(New-Guid)")
$source = New-Item -ItemType Directory -Path (Join-Path $work.FullName 'package')
$output = Join-Path $work.FullName 'probe.msix'
Copy-Item -LiteralPath 'probe.exe' -Destination $source.FullName
Add-Type -AssemblyName System.Drawing
foreach ($size in 44, 50, 150) {
    $bitmap = [System.Drawing.Bitmap]::new($size, $size)
    try {
        $bitmap.Save((Join-Path $source.FullName "logo$size.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $bitmap.Dispose()
    }
}
@'
<?xml version="1.0" encoding="utf-8"?>
<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"
         xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10"
         xmlns:rescap="http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities"
         IgnorableNamespaces="uap rescap">
  <Identity Name="Kit.Fixture" Publisher="CN=Kit Fixture" Version="2.0.0.0" ProcessorArchitecture="x64" />
  <Properties>
    <DisplayName>Kit Fixture</DisplayName>
    <PublisherDisplayName>Kit Fixture</PublisherDisplayName>
    <Logo>logo50.png</Logo>
  </Properties>
  <Resources><Resource Language="en-us" /></Resources>
  <Dependencies>
    <TargetDeviceFamily Name="Windows.Desktop" MinVersion="10.0.19041.0" MaxVersionTested="10.0.22621.0" />
  </Dependencies>
  <Applications>
    <Application Id="Probe" Executable="probe.exe" EntryPoint="Windows.FullTrustApplication">
      <uap:VisualElements DisplayName="Kit Fixture" Description="Unsigned test fixture"
          Square150x150Logo="logo150.png" Square44x44Logo="logo44.png" BackgroundColor="transparent" />
    </Application>
  </Applications>
  <Capabilities><rescap:Capability Name="runFullTrust" /></Capabilities>
</Package>
'@ | Set-Content -LiteralPath (Join-Path $source.FullName 'AppxManifest.xml') -Encoding utf8
& $builder pack /d $source.FullName /p $output
if ($LASTEXITCODE -ne 0) { throw 'Could not package the Windows fixture' }
# Use only local inert metadata fixtures. Never install the test packages.
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$manifest = Get-Content -LiteralPath (Join-Path $source.FullName 'AppxManifest.xml') -Raw
$fixtures = foreach ($case in 'duplicate', 'doctype', 'oversized') {
    $path = Join-Path $work.FullName "$case.msix"
    $xml = switch ($case) {
        'doctype' { $manifest.Replace('<Package xmlns=', '<!DOCTYPE Package><Package xmlns=') }
        'oversized' { $manifest + (' ' * 1048576) }
        default { $manifest }
    }
    $archive = [IO.Compression.ZipFile]::Open($path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        $names = @('AppxManifest.xml')
        if ($case -eq 'duplicate') { $names += 'appxmanifest.xml' }
        foreach ($name in $names) {
            $stream = $archive.CreateEntry($name).Open()
            try {
                $bytes = [Text.Encoding]::UTF8.GetBytes($xml)
                $stream.Write($bytes, 0, $bytes.Length)
            } finally { $stream.Dispose() }
        }
    } finally { $archive.Dispose() }
    $path
}
dart pub global run fvm:main dart run tool/verify_windows_trust.dart $signedTool $thumbprint $output @fixtures
if ($LASTEXITCODE -ne 0) { throw 'Windows trust probe failed' }
