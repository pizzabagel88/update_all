# Function library: dot-sourced by UpdateAll.ps1 to share run context. Importing does not run updates.

function Update-WindowsAndDrivers {
    if (-not (Should-RunPhase 'Windows') -or $SkipWindowsUpdate) { return }

    Write-Section 'Updating Windows, Microsoft Update, and drivers...'

    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would install PSWindowsUpdate if needed and run Microsoft Update and driver passes.'
        Add-SectionResult -Name 'Windows Update' -Status 'Audit' -Details 'Would run Windows + Microsoft Update + drivers'
        return
    }

    try {
        if (-not (Test-IsAdmin)) {
            Write-Warn 'Not running as administrator. Windows Update and driver updates skipped.'
            Write-Host '  To enable this section, run the script as Administrator.' -ForegroundColor Gray
            Add-SectionResult -Name 'Windows Update' -Status 'Skipped' -Details 'Administrator privileges required'
            return
        }

        if (-not (Confirm-RiskyAction -Prompt 'Proceed with Windows Update install passes?' -DefaultNo)) {
            Write-Host '  Windows Update skipped by user choice' -ForegroundColor Gray
            Add-SectionResult -Name 'Windows Update' -Status 'Skipped' -Details 'Skipped by prompt'
            return
        }

        if (Get-Module -Name PSWindowsUpdate) {
            Remove-Module PSWindowsUpdate -Force -ErrorAction SilentlyContinue
        }

        if (-not (Get-Module -ListAvailable -Name PSWindowsUpdate)) {
            Write-Host '  Installing PSWindowsUpdate module...' -ForegroundColor Gray
            Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser -ErrorAction SilentlyContinue | Out-Null
            Install-Module -Name PSWindowsUpdate -Force -Scope CurrentUser -AllowClobber -ErrorAction SilentlyContinue
        }

        if (Get-Module -ListAvailable -Name PSWindowsUpdate) {
            Import-Module PSWindowsUpdate -Force

            try {
                Add-WUServiceManager -MicrosoftUpdate -Confirm:$false | Out-Null
                Write-Ok 'Microsoft Update service registered'
            } catch {
                Write-Warn 'Microsoft Update service registration failed or already exists'
            }

            Write-Host '  Installing Windows and Microsoft updates...' -ForegroundColor Gray
            Write-Host '  This may take 10-30 minutes...' -ForegroundColor Gray
            Write-Host '  Please wait, do not interrupt...' -ForegroundColor Gray
            Write-BlankLine
            Get-WindowsUpdate -MicrosoftUpdate -AcceptAll -Install -AutoReboot -Confirm:$false

            try {
                Write-BlankLine
                Write-Host '  Running driver-focused Windows Update pass...' -ForegroundColor Gray
                Write-Host '  Checking for driver updates...' -ForegroundColor Gray
                Get-WindowsUpdate -MicrosoftUpdate -Category Drivers -AcceptAll -Install -AutoReboot -Confirm:$false
            } catch {
                Write-Warn 'Driver-focused Windows Update pass failed or no driver updates were available'
            }

            Write-Ok 'Windows Update pass completed'
            Add-SectionResult -Name 'Windows Update' -Status 'Success' -Details 'Windows and driver update passes completed'
        } else {
            Write-Warn 'PSWindowsUpdate installation failed. Skipping Windows Update.'
            Add-SectionResult -Name 'Windows Update' -Status 'Failed' -Details 'PSWindowsUpdate unavailable after install attempt'
        }
    } catch {
        Write-Err ('Windows Update failed: ' + $_)
        Add-SectionResult -Name 'Windows Update' -Status 'Failed' -Details $_.ToString()
    }
}

function Update-MicrosoftStoreApps {
    if (-not (Should-RunPhase 'Core')) { return }

    Write-Section 'Checking Microsoft Store source and app coverage...'

    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would verify WinGet sources and request a Microsoft Store update scan.'
        Add-SectionResult -Name 'Microsoft Store Coverage' -Status 'Audit' -Details 'Would verify sources and request a Store update scan'
        return
    }

    $commandPresent = $false
    $sourceSucceeded = $false
    if ($script:Capabilities.ContainsKey('winget') -and $script:Capabilities['winget']) {
        $commandPresent = $true
        try {
            Write-Host '  Listing winget sources...' -ForegroundColor Gray
            $sourceResult = Invoke-TimedExternalCommand -FilePath 'winget' -Arguments @('source','list')
            if (-not $sourceResult.Success) { throw ('winget source list failed: ' + $sourceResult.Error) }
            Write-Ok 'winget source list completed'
            $sourceSucceeded = $true
        } catch {
            Write-Err ('winget source list failed: ' + $_)
        }
    } else {
        Write-Host '  winget not found (skipped)' -ForegroundColor Gray
    }

    $storeScanSucceeded = $false
    try {
        Write-Host '  Requesting updates for all Microsoft Store apps...' -ForegroundColor Gray
        $manager = Get-CimInstance -Namespace 'root\cimv2\mdm\dmmap' -ClassName 'MDM_EnterpriseModernAppManagement_AppManagement01' -ErrorAction Stop | Select-Object -First 1
        if (-not $manager) { throw 'Microsoft Store app-management service is unavailable.' }
        $scan = Invoke-CimMethod -InputObject $manager -MethodName 'UpdateScanMethod' -ErrorAction Stop
        if ($null -ne $scan.ReturnValue -and $scan.ReturnValue -ne 0) { throw "Store update scan returned $($scan.ReturnValue)." }
        $storeScanSucceeded = $true
        Write-Ok 'Microsoft Store update scan requested for every installed Store app'
    } catch {
        Write-ExpectedWarn ('Microsoft Store update scan could not be requested: ' + $_.Exception.Message)
    }

    if ($sourceSucceeded -and $storeScanSucceeded) {
        Add-SectionResult -Name 'Microsoft Store Coverage' -Status 'Success' -Details 'Sources verified; update scan requested for all Store apps'
    } elseif ($commandPresent -or $storeScanSucceeded) {
        Add-SectionResult -Name 'Microsoft Store Coverage' -Status 'ExpectedLimit' -Details 'One coverage check was unavailable; WinGet package updates continue separately'
    } else {
        Add-SectionResult -Name 'Microsoft Store Coverage' -Status 'ExpectedLimit' -Details 'WinGet and Store update scan unavailable'
    }
}

function Report-SystemState {
    if (-not (Should-RunPhase 'Core')) { return }

    Write-Section 'Reporting current system state...'
    try {
        $pending = Test-PendingReboot
        Write-Host ('  Pending reboot right now: ' + $pending.IsPending) -ForegroundColor Gray
        if ($pending.IsPending -and $pending.Reasons) {
            Write-Host ('  Reboot reasons: ' + ($pending.Reasons -join ', ')) -ForegroundColor Gray
        }

        $py = Get-CommandVersion -CommandName 'python' -VersionScript { python --version 2>&1 }
        $wg = Get-CommandVersion -CommandName 'winget' -VersionScript { winget --version 2>$null }

        if ($py) { Write-Host ('  Python: ' + $py) -ForegroundColor Gray }
        if ($wg) { Write-Host ('  winget: ' + $wg) -ForegroundColor Gray }

        if ($script:Capabilities['dotnet']) {
            if (Test-DotNetSdkInstalled) {
                $sdks = & dotnet --list-sdks 2>$null
                if ($sdks) {
                    Write-Host ('  .NET SDKs: ' + (($sdks | Select-Object -First 3) -join '; ')) -ForegroundColor Gray
                }
            } else {
                Write-Host '  .NET SDKs: none detected (runtime-only or host-only install)' -ForegroundColor Gray
            }
        }

        Add-SectionResult -Name 'System State' -Status 'Success' -Details 'Current reboot state and key tool versions reported'
    } catch {
        Write-Warn ('System state reporting encountered an issue: ' + $_)
        Add-SectionResult -Name 'System State' -Status 'Partial' -Details $_.ToString()
    }
}

function Update-WSLDistros {
    if (-not (Should-RunPhase 'Packages') -or $SkipWSL) { return }

    Write-Section 'Updating WSL components...'
    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would update WSL components.'
        Add-SectionResult -Name 'WSL Components' -Status 'Audit' -Details 'Would update WSL'
        return
    }

    $commandPresent = $false
    $actions = New-Object System.Collections.Generic.List[object]

    $commandPresent = Invoke-IfCommandExists -CommandName 'wsl' -MissingMessage 'wsl not found (skipped)' -Action {
        try {
            Write-Host '  Updating WSL components...' -ForegroundColor Gray
            $r = Invoke-CommandWithRetry -FilePath 'wsl' -Arguments @('--update') -MaxAttempts $NetworkRetryCount
            $actions.Add([pscustomobject]@{ Name='WSL update'; Success=$r.Success; ExitCode=$r.ExitCode }) | Out-Null
            if ($r.Success) { Write-Ok 'WSL components updated' }
            else { Write-Err ('WSL update failed: ' + $(if ($r.Error) { $r.Error } else { 'exit code ' + $r.ExitCode })) }
        } catch {
            Write-Err ('WSL update failed: ' + $_)
            $actions.Add([pscustomobject]@{ Name='WSL'; Success=$false; ExitCode=$null }) | Out-Null
        }
    }

    if (-not $commandPresent) {
        Add-SectionResult -Name 'WSL Components' -Status 'Skipped' -Details 'wsl not installed'
        return
    }

    $total = $actions.Count
    $successes = @($actions | Where-Object { $_.Success }).Count

    if ($total -eq 0) {
        Add-SectionResult -Name 'WSL Components' -Status 'Skipped' -Details 'No WSL actions performed'
    } elseif ($successes -eq $total) {
        Add-SectionResult -Name 'WSL Components' -Status 'Success' -Details 'WSL components updated successfully'
    } else {
        Add-SectionResult -Name 'WSL Components' -Status 'Failed' -Details 'WSL update failed'
    }
}

function Update-DefenderSignatures {
    if (-not (Should-RunPhase 'Core') -or $SkipDefender) { return }

    Write-Section 'Updating Windows Defender signatures...'
    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would update Windows Defender signatures.'
        Add-SectionResult -Name 'Defender Signatures' -Status 'Audit' -Details 'Would update Windows Defender definitions'
        return
    }

    try {
        if (-not (Test-IsAdmin)) {
            Write-Warn 'Not running as administrator. Windows Defender signature update skipped.'
            Write-Host '  To enable this section, run the script as Administrator.' -ForegroundColor Gray
            Add-SectionResult -Name 'Defender Signatures' -Status 'Skipped' -Details 'Administrator privileges required'
            return
        }

        Write-Host '  Updating Windows Defender signatures...' -ForegroundColor Gray
        $defenderResult = Invoke-CommandWithRetry -FilePath "$env:ProgramFiles\Windows Defender\MpCmdRun.exe" -Arguments @('-SignatureUpdate') -MaxAttempts $NetworkRetryCount
        if ($defenderResult.Success) {
            Write-Ok 'Windows Defender signatures updated'
            Add-SectionResult -Name 'Defender Signatures' -Status 'Success' -Details 'Signatures updated successfully'
        } elseif ($defenderResult.ExitCode -eq 2) {
            Write-Warn 'Windows Defender signature update encountered a network error (exit code 2)'
            Write-Host '  This is often a transient issue with Windows Update servers.' -ForegroundColor Gray
            Write-Host '  Signatures may still be reasonably current.' -ForegroundColor Gray
            Add-SectionResult -Name 'Defender Signatures' -Status 'ExpectedLimit' -Details 'Network error with Windows Update servers (exit code 2)'
        } else {
            Write-Err ('Windows Defender signature update failed (exit code ' + $defenderResult.ExitCode + ')')
            Add-SectionResult -Name 'Defender Signatures' -Status 'Failed' -Details ('Exit code: ' + $defenderResult.ExitCode)
        }
    } catch {
        Write-Err ('Windows Defender signature update failed: ' + $_)
        Add-SectionResult -Name 'Defender Signatures' -Status 'Failed' -Details $_.ToString()
    }
}

function Update-OllamaModels {
    if (-not (Should-RunPhase 'Tools') -or $SkipOllama) { return }

    Write-Section 'Updating Ollama models...'
    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would update Ollama models.'
        Add-SectionResult -Name 'Ollama Models' -Status 'Audit' -Details 'Would update Ollama models'
        return
    }

    $commandPresent = $false
    $actions = New-Object System.Collections.Generic.List[object]

    $commandPresent = Invoke-IfCommandExists -CommandName 'ollama' -MissingMessage 'ollama not found (skipped)' -Action {
        try {
            Write-Host '  Checking for installed Ollama models...' -ForegroundColor Gray
            Write-Host '  This may take a moment if models are large...' -ForegroundColor Gray

            $models = @()
            $modelsOverallSuccess = $false

            $modelListResult = Invoke-TimedExternalCommand -FilePath 'ollama' -Arguments @('list')
            $models = $modelListResult.Output -split "`r?`n"
            $modelsOverallSuccess = $modelListResult.Success

            if ($modelsOverallSuccess -and $models) {
                $modelList = @($models | Select-Object -Skip 1 | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                if ($modelList.Count -gt 0) {
                    Write-Host "  Found $($modelList.Count) Ollama model(s)" -ForegroundColor Cyan
                    foreach ($modelLine in $modelList) {
                        $modelName = ($modelLine -split '\s+')[0]
                        if (-not [string]::IsNullOrWhiteSpace($modelName)) {
                            Write-Host "    Pulling latest for $modelName..." -ForegroundColor Gray
                            Write-Host "    Downloading model updates..." -ForegroundColor Gray
                            $pullResult = Invoke-CommandWithRetry -FilePath 'ollama' -Arguments @('pull',$modelName) -MaxAttempts $NetworkRetryCount
                            $actions.Add([pscustomobject]@{ Name=$modelName; Success=$pullResult.Success; ExitCode=$pullResult.ExitCode }) | Out-Null
                            if ($pullResult.Success) { Write-Ok "Ollama model '$modelName' updated" }
                            else { Write-Err ("Ollama model '$modelName' update failed (exit code " + $pullResult.ExitCode + ")") }
                        }
                    }
                } else {
                    Write-Host '  No Ollama models found' -ForegroundColor Green
                }
            } else {
                Write-Host '  No Ollama models found' -ForegroundColor Gray
            }
        } catch {
            Write-Err ('Ollama model update failed: ' + $_)
            $actions.Add([pscustomobject]@{ Name='Ollama'; Success=$false; ExitCode=$null }) | Out-Null
        }
    }

    if (-not $commandPresent) {
        Add-SectionResult -Name 'Ollama Models' -Status 'Skipped' -Details 'ollama not installed'
        return
    }

    $total = $actions.Count
    $successes = @($actions | Where-Object { $_.Success }).Count

    if ($total -eq 0) {
        Add-SectionResult -Name 'Ollama Models' -Status 'Skipped' -Details 'No Ollama models found'
    } elseif ($successes -eq $total) {
        Add-SectionResult -Name 'Ollama Models' -Status 'Success' -Details ($successes.ToString() + '/' + $total + ' models updated')
    } elseif ($successes -gt 0) {
        Add-SectionResult -Name 'Ollama Models' -Status 'Partial' -Details ($successes.ToString() + '/' + $total + ' models updated')
    } else {
        Add-SectionResult -Name 'Ollama Models' -Status 'Failed' -Details ('0/' + $total + ' models updated')
    }
}

function Update-Apt {
    if (-not (Should-RunPhase 'Packages') -or $SkipApt) { return }

    Write-Section 'Updating apt packages (WSL)...'
    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would update apt packages in WSL.'
        Add-SectionResult -Name 'Apt Packages' -Status 'Audit' -Details 'Would update apt packages'
        return
    }

    $commandPresent = $false
    $actions = New-Object System.Collections.Generic.List[object]

    $commandPresent = Invoke-IfCommandExists -CommandName 'wsl' -MissingMessage 'wsl not found (skipped)' -Action {
        try {
            Write-Host '  Checking for apt in WSL...' -ForegroundColor Gray
            $listResult = Invoke-TimedExternalCommand -FilePath 'wsl' -Arguments @('--list','--quiet') -TimeoutSeconds 60
            $distroList = if ($listResult.Success) {
                @($listResult.Output -split "`r?`n" | ForEach-Object { $_.Trim([char]0).Trim() } |
                    Where-Object { $_ -and $_ -notmatch '^(docker-desktop|docker-desktop-data)$' })
            } else { @() }
            if ($listResult.Success -and $distroList.Count -eq 0) {
                Write-Host '  No user WSL distributions found; internal Docker distributions are excluded.' -ForegroundColor Gray
            }
            $jobs = @()
            foreach ($distro in $distroList) {
                $jobs += Start-Job -ScriptBlock {
                    param($DistroName)
                    $manager = $null
                    $updateCommand = $null
                    foreach ($candidate in @(
                        @{ Name='apt'; Command='DEBIAN_FRONTEND=noninteractive apt-get update && DEBIAN_FRONTEND=noninteractive apt-get upgrade -y' },
                        @{ Name='dnf'; Command='dnf upgrade -y' },
                        @{ Name='yum'; Command='yum update -y' },
                        @{ Name='pacman'; Command='pacman -Syu --noconfirm' },
                        @{ Name='zypper'; Command='zypper --non-interactive update' }
                    )) {
                        & wsl.exe --distribution $DistroName -- sh -lc "command -v $($candidate.Name)" 2>$null | Out-Null
                        if ($LASTEXITCODE -eq 0) { $manager=$candidate.Name; $updateCommand=$candidate.Command; break }
                    }
                    if (-not $manager) { return [pscustomobject]@{ Distro=$DistroName; Manager=$null; ExitCode=$null } }
                    & wsl.exe --distribution $DistroName --user root -- sh -lc $updateCommand 2>&1 | Out-Null
                    $updateExit = $LASTEXITCODE
                    [pscustomobject]@{ Distro=$DistroName; Manager=$manager; ExitCode=$updateExit }
                } -ArgumentList $distro
            }
            if ($jobs.Count -gt 0) { $null = Wait-Job -Job $jobs -Timeout $CommandTimeoutSeconds }
            $aptFound = $false
            foreach ($job in $jobs) {
                if ($job.State -ne 'Completed') {
                    Stop-Job -Job $job -ErrorAction SilentlyContinue
                    $actions.Add([pscustomobject]@{ Name='WSL distro timeout'; Success=$false; ExitCode=$null }) | Out-Null
                } else {
                    $item = Receive-Job -Job $job -ErrorAction SilentlyContinue
                    if ($item -and $item.Manager) {
                        $aptFound = $true
                        $updateSuccess = ($item.ExitCode -eq 0)
                        $actions.Add([pscustomobject]@{ Name=($item.Distro + ' ' + $item.Manager); Success=$updateSuccess; ExitCode=$item.ExitCode }) | Out-Null
                        if ($updateSuccess) { Write-Ok ("$($item.Manager) packages updated in '$($item.Distro)'") }
                        else { Write-Err ("$($item.Manager) update failed in '$($item.Distro)' (exit $($item.ExitCode))") }
                    }
                }
                Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
            }
            if (-not $aptFound) {
                Write-Host '  No supported package manager found in any user WSL distro (skipped)' -ForegroundColor Gray
            }
        } catch {
            Write-Err ('apt update failed: ' + $_)
            $actions.Add([pscustomobject]@{ Name='apt'; Success=$false; ExitCode=$null }) | Out-Null
        }
    }

    if (-not $commandPresent) {
        Add-SectionResult -Name 'Apt Packages' -Status 'Skipped' -Details 'wsl not installed or no supported distro package manager available'
        return
    }

    $total = $actions.Count
    $successes = @($actions | Where-Object { $_.Success }).Count

    if ($total -eq 0) {
        Add-SectionResult -Name 'Apt Packages' -Status 'Skipped' -Details 'No user distro with a supported package manager'
    } elseif ($successes -eq $total) {
        Add-SectionResult -Name 'Apt Packages' -Status 'Success' -Details ($successes.ToString() + '/' + $total + ' apt operations succeeded')
    } elseif ($successes -gt 0) {
        Add-SectionResult -Name 'Apt Packages' -Status 'Partial' -Details ($successes.ToString() + '/' + $total + ' apt operations succeeded')
    } else {
        Add-SectionResult -Name 'Apt Packages' -Status 'Failed' -Details ('0/' + $total + ' apt operations succeeded')
    }
}

function Update-PowerShellHelp {
    if (-not (Should-RunPhase 'Tools') -or $SkipPowerShellHelp) { return }

    Write-Section 'Updating PowerShell help...'
    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would update PowerShell help.'
        Add-SectionResult -Name 'PowerShell Help' -Status 'Audit' -Details 'Would update PowerShell help files'
        return
    }

    try {
        Write-Host '  Updating PowerShell help...' -ForegroundColor Gray
        Write-Host '  Downloading help files...' -ForegroundColor Gray
        Update-Help -Force -ErrorAction SilentlyContinue | Out-Null
        Write-Ok 'PowerShell help updated'
        Add-SectionResult -Name 'PowerShell Help' -Status 'Success' -Details 'Help files updated'
    } catch {
        Write-Err ('PowerShell help update failed: ' + $_)
        Add-SectionResult -Name 'PowerShell Help' -Status 'Partial' -Details $_.ToString()
    }
}

function Update-PowerShellPlatform {
    if (-not (Should-RunPhase 'Tools') -or $SkipPowerShell7) { return }

    Write-Section 'Updating PowerShell platform and resources...'
    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would install/update PowerShell 7 and update installed PowerShell resources.'
        Add-SectionResult -Name 'PowerShell Platform' -Status 'Audit' -Details 'Would maintain PowerShell 7 and installed resources'
        return
    }

    $actions = New-Object System.Collections.Generic.List[object]
    if (-not $script:Capabilities['pwsh']) {
        if ($script:Capabilities['winget']) {
            Write-Host '  PowerShell 7 is not installed; installing the stable release with WinGet...' -ForegroundColor Gray
            $install = Invoke-TimedExternalCommand -FilePath 'winget' -Arguments @('install','--id','Microsoft.PowerShell','--exact','--source','winget','--accept-source-agreements','--accept-package-agreements','--silent') -Activity 'PowerShell 7 installation'
            $alreadyCurrent = ($install.Output + $install.Error) -match 'existing package already installed|No available upgrade|No newer package versions'
            $pwshPath = Find-CommandExecutable -CommandName 'pwsh'
            $available = [bool]$pwshPath
            $actions.Add([pscustomobject]@{ Name='PowerShell 7 install'; Success=($available -and ($install.Success -or $alreadyCurrent)) }) | Out-Null
            if ($available -and ($install.Success -or $alreadyCurrent)) {
                if ($install.Success) { Write-Ok 'PowerShell 7 installed' } else { Write-Ok 'PowerShell 7 is already installed and current' }
                $script:Capabilities['pwsh']=$true
                $script:CommandPaths['pwsh']=$pwshPath
            } else {
                $detail = ($install.Output + "`n" + $install.Error).Trim()
                Write-Err ('PowerShell 7 installation failed: ' + $(if ($detail) { $detail } else { 'exit ' + $install.ExitCode }))
            }
        } else {
            Write-Warn 'PowerShell 7 is absent and WinGet is unavailable.'
            $actions.Add([pscustomobject]@{ Name='PowerShell 7 install'; Success=$false }) | Out-Null
        }
    } else {
        Write-Host '  Checking PowerShell 7 for updates...' -ForegroundColor Gray
        $upgrade = Invoke-TimedExternalCommand -FilePath 'winget' -Arguments @('upgrade','--id','Microsoft.PowerShell','--exact','--source','winget','--accept-source-agreements','--accept-package-agreements','--silent') -Activity 'PowerShell 7 update'
        $alreadyCurrent = ($upgrade.Output + $upgrade.Error) -match 'No available upgrade|No newer package versions|No applicable upgrade'
        $actions.Add([pscustomobject]@{ Name='PowerShell 7 update'; Success=($upgrade.Success -or $alreadyCurrent) }) | Out-Null
        if ($upgrade.Success) { Write-Ok 'PowerShell 7 updated' }
        elseif ($alreadyCurrent) { Write-Ok 'PowerShell 7 is current' }
        else { Write-Warn ('PowerShell 7 update check failed: ' + $upgrade.Error) }
    }

    if ($script:Capabilities['pwsh']) {
        Write-Host '  Updating installed PowerShell resources...' -ForegroundColor Gray
        $resourceScript = 'Set-PSRepository -Name PSGallery -InstallationPolicy Trusted -ErrorAction SilentlyContinue; Get-InstalledModule -ErrorAction SilentlyContinue | ForEach-Object { try { Update-Module -Name $_.Name -Force -ErrorAction Stop } catch { Write-Warning ("Could not update " + $_.Name + ": " + $_.Exception.Message) } }'
        $resources = Invoke-TimedExternalCommand -FilePath 'pwsh' -Arguments @('-NoProfile','-Command',$resourceScript) -Activity 'PowerShell resources'
        $actions.Add([pscustomobject]@{ Name='PowerShell resources'; Success=$resources.Success }) | Out-Null
        if ($resources.Output) { Write-Host $resources.Output }
        if ($resources.Success) { Write-Ok 'PowerShell resources checked' } else { Write-Warn ('PowerShell resource update failed: ' + $resources.Error) }
    }

    $successes = @($actions | Where-Object Success).Count
    if ($actions.Count -eq 0) { Add-SectionResult -Name 'PowerShell Platform' -Status 'Skipped' -Details 'No maintenance action available' }
    elseif ($successes -eq $actions.Count) { Add-SectionResult -Name 'PowerShell Platform' -Status 'Success' -Details "$successes/$($actions.Count) actions succeeded" }
    elseif ($successes -gt 0) { Add-SectionResult -Name 'PowerShell Platform' -Status 'Partial' -Details "$successes/$($actions.Count) actions succeeded" }
    else { Add-SectionResult -Name 'PowerShell Platform' -Status 'Failed' -Details 'PowerShell maintenance failed' }
}

function Update-DockerDesktop {
    if (-not (Should-RunPhase 'Tools') -or $SkipDocker) { return }

    Write-Section 'Checking Docker Desktop...'
    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would check Docker Desktop status and use its native updater when available.'
        Add-SectionResult -Name 'Docker Desktop' -Status 'Audit' -Details 'Would check status and native updates'
        return
    }
    if (-not $script:Capabilities['docker']) {
        Add-SectionResult -Name 'Docker Desktop' -Status 'Skipped' -Details 'Docker CLI not installed'
        return
    }

    $dockerService = Get-Service -Name 'com.docker.service' -ErrorAction SilentlyContinue
    $dockerProcess = Get-Process -Name 'Docker Desktop' -ErrorAction SilentlyContinue
    if (($dockerService -and $dockerService.Status -ne 'Running') -and -not $dockerProcess) {
        Write-Info 'Docker Desktop is stopped; native update check skipped because WinGet already provides update coverage.'
        Add-SectionResult -Name 'Docker Desktop' -Status 'Success' -Details 'Daemon stopped; update covered by WinGet'
        return
    }
    $status = Invoke-TimedExternalCommand -FilePath 'docker' -Arguments @('desktop','status') -TimeoutSeconds 30 -Activity 'Docker Desktop status'
    if ($status.Output) { Write-Host $status.Output }
    if (-not $status.Success) { Write-Info 'Docker Desktop is stopped; update availability can still be checked.' }

    $check = Invoke-TimedExternalCommand -FilePath 'docker' -Arguments @('desktop','update','--check-only') -TimeoutSeconds 120 -Activity 'Docker Desktop update check'
    $combined = ($check.Output + "`n" + $check.Error).Trim()
    if ($combined) { Write-Host $combined }
    if (-not $check.Success) {
        Write-ExpectedWarn 'The installed Docker CLI does not support a successful native update check; WinGet coverage remains active.'
        Add-SectionResult -Name 'Docker Desktop' -Status 'ExpectedLimit' -Details 'Native update check unavailable; covered by WinGet'
        return
    }
    if ($combined -match '(?i)(update is available|new version available)') {
        $update = Invoke-TimedExternalCommand -FilePath 'docker' -Arguments @('desktop','update','--quiet') -Activity 'Docker Desktop native update'
        if ($update.Success) {
            Write-Ok 'Docker Desktop updated with its native updater'
            Add-SectionResult -Name 'Docker Desktop' -Status 'Success' -Details 'Native update applied'
        } else {
            Write-Err ('Docker Desktop native update failed: ' + $update.Error)
            Add-SectionResult -Name 'Docker Desktop' -Status 'Failed' -Details 'Native updater failed'
        }
    } else {
        Write-Ok 'Docker Desktop is current'
        Add-SectionResult -Name 'Docker Desktop' -Status 'Success' -Details $(if ($status.Success) { 'Current and running' } else { 'Current; daemon stopped' })
    }
}
