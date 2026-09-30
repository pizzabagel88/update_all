# Function library: dot-sourced by UpdateAll.ps1 to share run context. Importing does not run updates.

function Update-WingetPackages {
    if (-not (Should-RunPhase 'Packages')) { return }

    Write-Section 'Updating WinGet sources and packages...'
    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would update WinGet sources, self-update, discover upgrades, and update each package.'
        Add-SectionResult -Name 'WinGet Packages' -Status 'Audit' -Details 'Would update sources, App Installer, and all packages'
        return
    }

    $commandPresent = $false
    $actions = New-Object System.Collections.Generic.List[object]

    $commandPresent = Invoke-IfCommandExists -CommandName 'winget' -MissingMessage 'winget not found (skipped)' -Action {
        $r1 = Invoke-ExternalCommand -FilePath 'winget' -Arguments @('source','update') -SuccessMessage 'winget sources updated' -FailurePrefix 'winget source update failed:'
        $actions.Add([pscustomobject]@{ Name='source update'; Success=$r1.Success; ExitCode=$r1.ExitCode }) | Out-Null

        # "No available upgrade" is a normal WinGet result, not a transient
        # network failure, so do not retry the App Installer self-check.
        $r2 = Invoke-TimedExternalCommand -FilePath 'winget' -Arguments @('upgrade','Microsoft.AppInstaller','--accept-source-agreements','--accept-package-agreements')
        $appInstallerCurrent = ($r2.Output + $r2.Error) -match 'No available upgrade|No newer package versions'
        $appInstallerSuccess = ($r2.Success -or $appInstallerCurrent)
        if ($appInstallerCurrent) { Write-Ok 'WinGet/App Installer is already current' }
        elseif ($r2.Success) { Write-Ok 'WinGet/App Installer updated' }
        else { Write-Warn ('WinGet/App Installer check returned exit ' + $r2.ExitCode) }
        $actions.Add([pscustomobject]@{ Name='App Installer check'; Success=$appInstallerSuccess; Deferred=$false; ExitCode=$r2.ExitCode }) | Out-Null

        Write-Host '  Checking for available package upgrades...' -ForegroundColor Gray
        $discovery = Get-WingetUpgradeDiscovery
        if ($discovery.Success) {
            $packageRows = @($discovery.Packages)
            $packageCount = $packageRows.Count
            if ($packageCount -gt 0) {
                Write-Host "  Found $packageCount packages available for upgrade:" -ForegroundColor Cyan
                foreach ($packageRow in $packageRows) {
                    Write-Host ("    - {0} ({1})" -f $packageRow.Name,$packageRow.Id) -ForegroundColor Gray
                }
                Write-Host '  Upgrading packages individually so one installer cannot block the rest...' -ForegroundColor Cyan

                foreach ($packageRow in $packageRows) {
                    $packageName = [string]$packageRow.Name
                    $packageId = [string]$packageRow.Id
                    if ([string]::IsNullOrWhiteSpace($packageId)) {
                        Write-Warn ("WinGet JSON row has no package ID; skipped: $packageName")
                        continue
                    }

                    if ($packageId -eq 'Microsoft.VisualStudioCode' -and (Get-Process -Name 'Code' -ErrorAction SilentlyContinue)) {
                        Write-Warn 'Visual Studio Code is running; its update is deferred until Code is closed.'
                        $actions.Add([pscustomobject]@{ Name=$packageName; Success=$true; Deferred=$true; ExitCode=$null }) | Out-Null
                        continue
                    }

                    Write-Host ("  Updating $packageName ($packageId)...") -ForegroundColor Gray
                    $packageResult = Invoke-TimedExternalCommand -FilePath 'winget' -Arguments @('upgrade','--id',$packageId,'--exact','--source',$packageRow.Source,'--include-unknown','--accept-source-agreements','--accept-package-agreements','--silent')
                    if ($packageResult.Output) { Write-Host $packageResult.Output }
                    $notApplicable = ($packageResult.Output + $packageResult.Error) -match 'No applicable upgrade found|does not apply to your system or requirements'
                    if ($packageResult.Success) {
                        Write-Ok "$packageName updated"
                    } elseif ($notApplicable) {
                        Write-ExpectedWarn "$packageName has a newer catalog version, but it is not applicable to this system."
                    } else {
                        Write-Err ("$packageName update failed (exit $($packageResult.ExitCode))")
                    }
                    $actions.Add([pscustomobject]@{ Name=$packageName; Success=($packageResult.Success -or $notApplicable); Deferred=$notApplicable; ExitCode=$packageResult.ExitCode }) | Out-Null
                }
            } else {
                Write-Host '  No packages available for upgrade' -ForegroundColor Green
            }
        } else {
            $actions.Add([pscustomobject]@{ Name='upgrade discovery'; Success=$false; Deferred=$false; ExitCode=$discovery.ExitCode }) | Out-Null
            Write-Err ('WinGet upgrade discovery failed: ' + $discovery.Error)
        }
    }

    if (-not $commandPresent) {
        Add-SectionResult -Name 'WinGet Packages' -Status 'Skipped' -Details 'winget not installed'
        return
    }

    $total = $actions.Count
    $successes = @($actions | Where-Object { $_.Success }).Count
    $failures = $total - $successes
    $deferred = @($actions | Where-Object { $_.Deferred }).Count

    if ($total -eq 0) {
        Add-SectionResult -Name 'WinGet Packages' -Status 'Failed' -Details 'winget present, but no actions were tracked'
    } elseif ($failures -eq 0 -and $deferred -gt 0) {
        Add-SectionResult -Name 'WinGet Packages' -Status 'ExpectedLimit' -Details ($deferred.ToString() + ' package(s) deferred because they were running or not applicable; all other actions succeeded')
    } elseif ($failures -eq 0) {
        Add-SectionResult -Name 'WinGet Packages' -Status 'Success' -Details ($successes.ToString() + '/' + $total + ' actions succeeded')
    } elseif ($successes -gt 0) {
        $failedList = ($actions | Where-Object { -not $_.Success } | ForEach-Object { $_.Name + ' (exit ' + $_.ExitCode + ')' }) -join '; '
        Add-SectionResult -Name 'WinGet Packages' -Status 'Partial' -Details ($successes.ToString() + '/' + $total + ' actions succeeded; failed: ' + $failedList)
    } else {
        $failedList = ($actions | ForEach-Object { $_.Name + ' (exit ' + $_.ExitCode + ')' }) -join '; '
        Add-SectionResult -Name 'WinGet Packages' -Status 'Failed' -Details ('0/' + $total + ' actions succeeded; failed: ' + $failedList)
    }
}

function Update-CommonPackageManagers {
    if (-not (Should-RunPhase 'Packages')) { return }

    Write-Section 'Updating Chocolatey, Scoop, npm, pnpm, and Yarn...'

    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would update detected package managers.'
        Add-SectionResult -Name 'Common Package Managers' -Status 'Audit' -Details 'Would update choco/scoop/npm/pnpm/yarn if present'
        return
    }

    Write-Host '  Checking for package managers...' -ForegroundColor Gray
    $actions = New-Object System.Collections.Generic.List[object]

    $null = Invoke-IfCommandExists -CommandName 'choco' -MissingMessage 'Chocolatey not found (skipped)' -Action {
        Write-Host '  Chocolatey found. Updating packages...' -ForegroundColor Gray
        $r = Invoke-ExternalCommand -FilePath 'choco' -Arguments @('upgrade','all','-y') -SuccessMessage 'Chocolatey packages updated' -FailurePrefix 'Chocolatey update failed:'
        $actions.Add([pscustomobject]@{ Name='Chocolatey'; Success=$r.Success; ExitCode=$r.ExitCode }) | Out-Null
    }

    $null = Invoke-IfCommandExists -CommandName 'scoop' -MissingMessage 'Scoop not found (skipped)' -Action {
        Write-Host '  Scoop found. Updating packages...' -ForegroundColor Gray
        $r = Invoke-ExternalCommand -FilePath 'scoop' -Arguments @('update','*') -SuccessMessage 'Scoop packages updated' -FailurePrefix 'Scoop update failed:'
        $actions.Add([pscustomobject]@{ Name='Scoop'; Success=$r.Success; ExitCode=$r.ExitCode }) | Out-Null
    }

    $null = Invoke-IfCommandExists -CommandName 'npm' -MissingMessage 'npm not found (skipped)' -Action {
        Write-Host '  npm found. Updating global packages...' -ForegroundColor Gray
        $r = Invoke-ExternalCommand -FilePath 'npm' -Arguments @('update','-g') -SuccessMessage 'npm global packages updated' -FailurePrefix 'npm update failed:'
        $actions.Add([pscustomobject]@{ Name='npm'; Success=$r.Success; ExitCode=$r.ExitCode }) | Out-Null
    }

    $null = Invoke-IfCommandExists -CommandName 'pnpm' -MissingMessage 'pnpm not found (skipped)' -Action {
        Write-Host '  pnpm found. Updating global packages...' -ForegroundColor Gray
        $r = Invoke-ExternalCommand -FilePath 'pnpm' -Arguments @('update','-g') -SuccessMessage 'pnpm global packages updated' -FailurePrefix 'pnpm update failed:'
        $actions.Add([pscustomobject]@{ Name='pnpm'; Success=$r.Success; ExitCode=$r.ExitCode }) | Out-Null
    }

    $null = Invoke-IfCommandExists -CommandName 'yarn' -MissingMessage 'Yarn not found (skipped)' -Action {
        Write-Host '  Yarn found. Updating global packages...' -ForegroundColor Gray
        $r = Invoke-ExternalCommand -FilePath 'yarn' -Arguments @('global','upgrade') -SuccessMessage 'Yarn global packages updated' -FailurePrefix 'Yarn update failed:'
        $actions.Add([pscustomobject]@{ Name='Yarn'; Success=$r.Success; ExitCode=$r.ExitCode }) | Out-Null
    }

    $total = $actions.Count
    $successes = @($actions | Where-Object { $_.Success }).Count

    if ($total -eq 0) {
        Add-SectionResult -Name 'Common Package Managers' -Status 'Skipped' -Details 'No supported package managers found'
    } elseif ($successes -eq $total) {
        Add-SectionResult -Name 'Common Package Managers' -Status 'Success' -Details ($successes.ToString() + '/' + $total + ' managers updated')
    } elseif ($successes -gt 0) {
        Add-SectionResult -Name 'Common Package Managers' -Status 'Partial' -Details ($successes.ToString() + '/' + $total + ' managers updated')
    } else {
        Add-SectionResult -Name 'Common Package Managers' -Status 'Failed' -Details 'All detected manager updates failed'
    }
}

function Update-DotNetAndRust {
    if (-not (Should-RunPhase 'Tools')) { return }

    Write-Section 'Updating .NET and Rust tooling...'

    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would check for dotnet SDK before global tool updates and update Rust helpers if present.'
        Add-SectionResult -Name '.NET and Rust Tooling' -Status 'Audit' -Details 'Would check SDK and update tools'
        return
    }

    $dotnetStatus = 'Skipped'
    $dotnetDetails = 'dotnet not installed'

    if ($script:Capabilities['dotnet']) {
        Write-Host '  Checking for .NET SDK...' -ForegroundColor Gray
        if (Test-DotNetSdkInstalled) {
            Write-Host '  dotnet found and .NET SDK detected. Updating global tools...' -ForegroundColor Gray
            $dotnetResult = Invoke-CommandWithRetry -FilePath 'dotnet' -Arguments @('tool','update','--all','--global') -MaxAttempts $NetworkRetryCount
            if ($dotnetResult.Success) {
                Write-Ok '.NET global tools updated'
                $dotnetStatus = 'Success'
                $dotnetDetails = '.NET SDK detected; global tools updated'
            } else {
                Write-Warn '.NET built-in global tool update failed, trying dotnet-update-all-tools if available'
                if (Get-Command 'dotnet-update-all-tools' -ErrorAction SilentlyContinue) {
                    $fallbackResult = Invoke-CommandWithRetry -FilePath 'dotnet-update-all-tools' -MaxAttempts $NetworkRetryCount
                    if ($fallbackResult.Success) {
                        Write-Ok 'dotnet-update-all-tools completed'
                        $dotnetStatus = 'Success'
                        $dotnetDetails = '.NET SDK detected; fallback helper completed'
                    } else {
                        Write-Err ('dotnet-update-all-tools failed (exit code ' + $fallbackResult.ExitCode + ')')
                        $dotnetStatus = 'Partial'
                        $dotnetDetails = 'SDK detected; built-in and fallback helper failed'
                    }
                } else {
                    Write-Host '  dotnet-update-all-tools not found (skipped)' -ForegroundColor Gray
                    $dotnetStatus = 'Partial'
                    $dotnetDetails = 'SDK detected; built-in update failed and fallback helper absent'
                }
            }
        } else {
            Write-ExpectedWarn 'dotnet is present, but no .NET SDK is installed (runtime-only install detected). Skipping .NET global tool updates.'
            $dotnetStatus = 'ExpectedLimit'
            $dotnetDetails = 'dotnet runtime present without SDK'
        }
    } else {
        Write-Host '  dotnet not found (skipped)' -ForegroundColor Gray
    }

    $cargoStatus = 'Skipped'
    $cargoDetails = 'cargo not installed'

    $null = Invoke-IfCommandExists -CommandName 'cargo' -MissingMessage 'cargo not found (skipped)' -Action {
        Write-Host '  cargo found. Checking for cargo-install-update...' -ForegroundColor Gray
        Write-Host '  Checking Rust tooling...' -ForegroundColor Gray
        if (Get-Command 'cargo-install-update' -ErrorAction SilentlyContinue) {
            $cargoUpdateResult = Invoke-CommandWithRetry -FilePath 'cargo-install-update' -Arguments @('-a') -MaxAttempts $NetworkRetryCount
            if ($cargoUpdateResult.Success) {
                Write-Ok 'Rust cargo-installed binaries updated'
                $cargoStatus = 'Success'
                $cargoDetails = 'cargo-install-update completed'
            } else {
                Write-Err ('cargo-install-update failed (exit code ' + $cargoUpdateResult.ExitCode + ')')
                $cargoStatus = 'Failed'
                $cargoDetails = 'cargo-install-update failed'
            }
        } else {
            Write-Host '  cargo-install-update not found. Installing helper...' -ForegroundColor Gray
            $installHelperResult = Invoke-CommandWithRetry -FilePath 'cargo' -Arguments @('install','cargo-update') -MaxAttempts $NetworkRetryCount
            if ($installHelperResult.Success -and (Get-Command 'cargo-install-update' -ErrorAction SilentlyContinue)) {
                $cargoUpdateResult = Invoke-CommandWithRetry -FilePath 'cargo-install-update' -Arguments @('-a') -MaxAttempts $NetworkRetryCount
                if ($cargoUpdateResult.Success) {
                    Write-Ok 'Rust cargo-installed binaries updated'
                    $cargoStatus = 'Success'
                    $cargoDetails = 'cargo-update helper installed and updates applied'
                } else {
                    Write-Err ('cargo-install-update failed (exit code ' + $cargoUpdateResult.ExitCode + ')')
                    $cargoStatus = 'Partial'
                    $cargoDetails = 'helper installed, update pass failed'
                }
            } else {
                Write-Warn 'Could not install cargo-update helper'
                $cargoStatus = 'Partial'
                $cargoDetails = 'cargo present; helper install failed'
            }
        }
    }

    $combined = @($dotnetStatus, $cargoStatus)
    if ($combined -contains 'Failed') {
        Add-SectionResult -Name '.NET and Rust Tooling' -Status 'Partial' -Details ($dotnetDetails + '; ' + $cargoDetails)
    } elseif ($combined -contains 'Partial') {
        Add-SectionResult -Name '.NET and Rust Tooling' -Status 'Partial' -Details ($dotnetDetails + '; ' + $cargoDetails)
    } elseif ($combined -contains 'ExpectedLimit') {
        Add-SectionResult -Name '.NET and Rust Tooling' -Status 'ExpectedLimit' -Details ($dotnetDetails + '; ' + $cargoDetails)
    } elseif (($combined | Where-Object { $_ -eq 'Skipped' }).Count -eq 2) {
        Add-SectionResult -Name '.NET and Rust Tooling' -Status 'Skipped' -Details 'Neither dotnet nor cargo available'
    } else {
        Add-SectionResult -Name '.NET and Rust Tooling' -Status 'Success' -Details ($dotnetDetails + '; ' + $cargoDetails)
    }
}

function Update-AdditionalPythonTools {
    if (-not (Should-RunPhase 'Tools')) { return }

    Write-Section 'Updating Poetry and uv if present...'

    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would self-update Poetry and uv if present.'
        Add-SectionResult -Name 'Additional Python Tools' -Status 'Audit' -Details 'Would self-update Poetry and uv'
        return
    }

    $actions = New-Object System.Collections.Generic.List[object]

    $null = Invoke-IfCommandExists -CommandName 'poetry' -MissingMessage 'Poetry not found (skipped)' -Action {
        Write-Host '  Poetry found. Self-updating...' -ForegroundColor Gray
        $r = Invoke-CommandWithRetry -FilePath 'poetry' -Arguments @('self','update') -MaxAttempts $NetworkRetryCount
        $actions.Add([pscustomobject]@{ Name='Poetry'; Success=$r.Success; ExitCode=$r.ExitCode }) | Out-Null
        if ($r.Success) { Write-Ok 'Poetry updated' } else { Write-Err ('Poetry update failed (exit code ' + $r.ExitCode + ')') }
    }

    $null = Invoke-IfCommandExists -CommandName 'uv' -MissingMessage 'uv not found (skipped)' -Action {
        Write-Host '  uv found. Self-updating...' -ForegroundColor Gray
        $r = Invoke-CommandWithRetry -FilePath 'uv' -Arguments @('self','update') -MaxAttempts $NetworkRetryCount
        $actions.Add([pscustomobject]@{ Name='uv'; Success=$r.Success; ExitCode=$r.ExitCode }) | Out-Null
        if ($r.Success) { Write-Ok 'uv updated' } else { Write-Err ('uv update failed (exit code ' + $r.ExitCode + ')') }
    }

    $total = $actions.Count
    $successes = @($actions | Where-Object { $_.Success }).Count

    if ($total -eq 0) {
        Add-SectionResult -Name 'Additional Python Tools' -Status 'Skipped' -Details 'Poetry and uv not found'
    } elseif ($successes -eq $total) {
        Add-SectionResult -Name 'Additional Python Tools' -Status 'Success' -Details ($successes.ToString() + '/' + $total + ' tools updated')
    } elseif ($successes -gt 0) {
        Add-SectionResult -Name 'Additional Python Tools' -Status 'Partial' -Details ($successes.ToString() + '/' + $total + ' tools updated')
    } else {
        Add-SectionResult -Name 'Additional Python Tools' -Status 'Failed' -Details 'All detected Python tool updates failed'
    }
}
