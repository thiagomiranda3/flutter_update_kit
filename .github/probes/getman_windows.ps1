# Bind both disposable Getman slots to one short-lived code signing identity.
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows' -or
    $env:GITHUB_ACTIONS -ne 'true' -or $env:GITHUB_EVENT_NAME -ne 'workflow_dispatch') {
    throw 'Requires a manual run on a disposable hosted Windows VM'
}
$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=Getman Pilot' `
    -CertStoreLocation Cert:\CurrentUser\My -KeyExportPolicy NonExportable `
    -HashAlgorithm SHA256 -NotAfter (Get-Date).AddHours(2)
$id = $cert.Thumbprint
try {
    $public = Export-Certificate -Cert $cert -FilePath "$env:RUNNER_TEMP/pilot.cer"
    Import-Certificate -FilePath $public.FullName -CertStoreLocation Cert:\CurrentUser\TrustedPeople | Out-Null
    $runner = 'build/probe-base/getman.exe'
    $signature = Set-AuthenticodeSignature -FilePath $runner -Certificate $cert -HashAlgorithm SHA256
    if ($signature.Status -ne 'Valid') {
        Write-Host "Windows did not accept the test leaf ($($signature.Status)). Checking refusal."
    } else {
        $env:KIT_TEST_CERTIFICATE = $id
    }
    Copy-Item $runner build/probe-next/getman.exe -Force
    dart pub global run fvm:main dart run .github/probes/runner.dart --getman
    if ($LASTEXITCODE) { throw 'Getman failed' }
} finally {
    if (Test-Path "Cert:\CurrentUser\TrustedPeople\$id") { Remove-Item "Cert:\CurrentUser\TrustedPeople\$id" }
    Remove-Item "Cert:\CurrentUser\My\$id" -DeleteKey
}
