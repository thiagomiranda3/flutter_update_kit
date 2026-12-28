# Only invoked for the locally signed upgrade on a fresh, disposable hosted VM.
function Invoke-FixtureUpgrade {
    param([string]$Package, [string]$Thumbprint)
    if ($env:GITHUB_EVENT_NAME -ne 'workflow_dispatch' -or
        $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
        $env:GITHUB_ACTIONS -ne 'true' -or ![Environment]::UserInteractive -or
        (Split-Path $Package -Leaf) -ne 'fixture-2.msix' -or
        (Get-AppxPackage -Name example.desktop).Version -ne '1.0.0.0') {
        throw 'Expected interactive MSIX fixture with version 1 installed'
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $Package
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Thumbprint -ne $Thumbprint) {
        throw 'Unexpected MSIX publisher'
    }
    Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
    $desktop = [Windows.Automation.AutomationElement]::RootElement
    $all = [Windows.Automation.Condition]::TrueCondition
    $children = [Windows.Automation.TreeScope]::Children
    $descendants = [Windows.Automation.TreeScope]::Descendants
    $installer = Get-AppxPackage -Name Microsoft.DesktopAppInstaller
    if (!$installer -or (Get-Process AppInstaller -ErrorAction SilentlyContinue)) {
        throw 'Expected a fresh App Installer session'
    }
    $invoked = $false
    $confirmedLocal = $false
    $observed = ''
    $packagePath = (Get-Item -LiteralPath $Package).FullName
    $expected = Join-Path $installer.InstallLocation 'AppInstaller.exe'
    $frame = Join-Path $env:SystemRoot 'System32\ApplicationFrameHost.exe'
    Write-Host "Expected installer $expected"
    $seen = @{}
    Start-Process -FilePath "$env:SystemRoot\explorer.exe" -ArgumentList ('"' + $packagePath + '"')
    $until = [DateTime]::UtcNow.AddSeconds(35)
    while ([DateTime]::UtcNow -lt $until) {
        Start-Sleep -Milliseconds 600
        if ($invoked -and (Get-AppxPackage -Name example.desktop).Version -eq '2.0.0.0') {
            Write-Host 'App Installer UI upgraded Kit Fixture to 2.0.0.0'
            return
        }
        foreach ($window in $desktop.FindAll($children, $all)) {
            try {
                $owner = Get-Process -Id $window.Current.ProcessId -ErrorAction SilentlyContinue
                if (!$owner) { continue }
                if (!$seen.ContainsKey($owner.Id)) {
                    $seen[$owner.Id] = $true
                    Write-Host "Window owner $($owner.Name), class $($window.Current.ClassName)"
                }
                if ($owner.Path -ne $expected -and $owner.Path -ne $frame) { continue }
                $items = @($window.FindAll($descendants, $all))
                if ($owner.Path -eq $frame) {
                    # Packaged UIs can render inside a system-owned frame. Only
                    # inspect and invoke controls belonging to App Installer.
                    $ids = @(Get-Process AppInstaller -ErrorAction SilentlyContinue |
                        Where-Object Path -eq $expected | ForEach-Object Id)
                    $items = @($items | Where-Object { $ids -contains $_.Current.ProcessId })
                }
                $labels = ($items | ForEach-Object { $_.Current.Name }) -join ' | '
                if ($observed -ne $labels) {
                    $observed = $labels
                    Write-Host "App Installer: $labels"
                }
                # Only this signed, local fixture is eligible. It has no
                # external package dependencies or remote installer URI.
                $names = @($items | ForEach-Object { $_.Current.Name })
                if ($names -notcontains 'Update Kit Fixture?' -or
                    $names -notcontains 'Publisher: Kit Fixture' -or
                    $names -notcontains 'Version: 2.0.0.0' -or
                    $names -notcontains "Source: $packagePath") { continue }
                if ($invoked) {
                    if (!$confirmedLocal -and $names -contains 'Warning: Metered Connection' -and
                        $names -contains 'The network you are connected to is metered. Would you like to proceed? (extra charges may apply).') {
                        $yes = @($items | Where-Object {
                            $_.Current.ControlType -eq [Windows.Automation.ControlType]::Button -and
                            $_.Current.Name -eq 'Yes' -and $_.Current.IsEnabled
                        })
                        if ($yes.Count -eq 1) {
                            $confirmedLocal = $true
                            $yes[0].GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
                            Write-Host 'Confirmed local MSIX source on the hosted VM'
                        }
                    }
                    continue
                }
                $launch = @($items | Where-Object {
                    $_.Current.ControlType -eq [Windows.Automation.ControlType]::CheckBox -and
                    $_.Current.Name -match '^Launch'
                })
                if ($launch.Count -eq 1) {
                    $toggle = $launch[0].GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
                    if ($toggle.Current.ToggleState -eq 'On') { $toggle.Toggle(); continue }
                }
                $buttons = @($items | Where-Object {
                    $_.Current.ControlType -eq [Windows.Automation.ControlType]::Button -and
                    $_.Current.Name -in @('Update','Install') -and $_.Current.IsEnabled
                })
                if ($buttons.Count -eq 1) {
                    $invoked = $true
                    $buttons[0].GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
                    Write-Host 'Invoked the upgrade button'
                }
            } catch [Windows.Automation.ElementNotAvailableException] {
                # The dialog can replace controls while rendering.
            }
        }
    }
    Get-Process -Name '*AppInstaller*' -ErrorAction SilentlyContinue | Format-List Name,Path,MainWindowTitle | Out-String | Write-Host
    throw "App Installer did not upgrade the signed fixture (invoked=$invoked)"
}
