# Function library: dot-sourced by UpdateAll.ps1 to share run context. Importing does not run updates.

function Test-PendingReboot {
    $reasons = New-Object System.Collections.Generic.List[string]

    try {
        if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') {
            $reasons.Add('Component Based Servicing') | Out-Null
        }
    } catch {}

    try {
        if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') {
            $reasons.Add('Windows Update Auto Update') | Out-Null
        }
    } catch {}

    try {
        $pending = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name 'PendingFileRenameOperations' -ErrorAction SilentlyContinue
        if ($pending) {
            $reasons.Add('PendingFileRenameOperations') | Out-Null
        }
    } catch {}

    try {
        $ccm = Invoke-WmiMethod -Namespace 'root\ccm\ClientSDK' -Class 'CCM_ClientUtilities' -Name 'DetermineIfRebootPending' -ErrorAction SilentlyContinue
        if ($ccm -and ($ccm.RebootPending -or $ccm.IsHardRebootPending)) {
            $reasons.Add('ConfigMgr ClientSDK') | Out-Null
        }
    } catch {}

    [pscustomobject]@{
        IsPending = ($reasons.Count -gt 0)
        Reasons   = ($reasons | Sort-Object -Unique)
    }
}

function Get-SystemInventoryCached {
    if ($script:InventoryCache) { return $script:InventoryCache }
    Write-Host '  Building shared system inventory cache...' -ForegroundColor Gray
    $script:InventoryCache = [pscustomobject]@{
        ComputerSystem = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
        BIOS           = Get-CimInstance -ClassName Win32_BIOS -ErrorAction SilentlyContinue
        BaseBoard      = Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction SilentlyContinue
        OperatingSystem= Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
        GPUs           = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue)
        Disks          = @(Get-CimInstance -ClassName Win32_DiskDrive -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceType -ne 'USB' })
    }
    return $script:InventoryCache
}

function Select-UpdateCategories {
    if (-not $InteractiveMenu -or -not [Environment]::UserInteractive) { return }
    Write-BlankLine
    Write-Host 'Update categories (comma-separated; press Enter for All):' -ForegroundColor Cyan
    Write-Host '  1 Core   2 Packages   3 Tools   4 Windows   5 Snapshots   6 Hardware   A All' -ForegroundColor Gray
    $answer = Read-Host 'Selection [A]'
    if ([string]::IsNullOrWhiteSpace($answer) -or $answer -match '^(a|all)$') {
        $script:SelectedCategories = @('All')
        return
    }
    $map = @{ '1'='Core'; '2'='Packages'; '3'='Tools'; '4'='Windows'; '5'='Snapshots'; '6'='Hardware' }
    $chosen = @()
    foreach ($entry in ($answer -split ',')) {
        $key = $entry.Trim()
        if ($map.ContainsKey($key)) { $chosen += $map[$key] }
        elseif ($key -in @('Core','Packages','Tools','Windows','Snapshots','Hardware')) { $chosen += $key }
    }
    if ($chosen.Count -eq 0) { $chosen = @('All') }
    $script:SelectedCategories = @($chosen | Select-Object -Unique)
}

function Should-RunPhase {
    param([string]$Phase)

    if ($Phase -eq 'Hardware' -and $SkipHardware) { return $false }
    if ($script:SelectedCategories -notcontains 'All' -and $script:SelectedCategories -notcontains $Phase) { return $false }

    switch ($Mode) {
        'All'     { return $true }
        'Fast'    { return ($Phase -in @('Core','Packages','Tools','Snapshots')) }
        'Full'    { return ($Phase -in @('Core','Packages','Tools','Windows','Snapshots')) }
        'Drivers' { return ($Phase -in @('Hardware','Windows','Snapshots','Core')) }
        default   { return $true }
    }
}

function Confirm-RiskyAction {
    param(
        [string]$Prompt,
        [switch]$DefaultNo
    )

    if (-not $PromptForRiskyActions) { return $true }
    $suffix = if ($DefaultNo) { ' [y/N]' } else { ' [Y/n]' }
    $answer = Read-Host ($Prompt + $suffix)
    if ([string]::IsNullOrWhiteSpace($answer)) {
        return (-not $DefaultNo)
    }
    return ($answer -match '^(y|yes)$')
}

function Initialize-Capabilities {
    Write-Section 'Preflight checks, capability map, and housekeeping...'

    $script:Context.IsAdmin = Test-IsAdmin
    if ($script:Context.IsAdmin) {
        Write-Ok 'Running as administrator'
    } else {
        Write-Warn 'Not running as administrator'
    }

    Write-Host '  Checking for installed commands...' -ForegroundColor Gray
    Initialize-PythonTarget
    foreach ($cmd in @('winget','python','pipx','choco','scoop','npm','pnpm','yarn','dotnet','cargo','poetry','uv','wsl','ollama','docker','pwsh')) {
        $cmdPath = if ($cmd -eq 'python') { $script:PythonTarget } else { Find-CommandExecutable -CommandName $cmd }
        if ($cmdPath) {
            $script:Capabilities[$cmd] = $true
            $script:CommandPaths[$cmd] = $cmdPath
        } else {
            $script:Capabilities[$cmd] = $false
        }
    }

    if (-not $AuditOnly) {
        try {
            Write-Host '  Cleaning up old logs and snapshots...' -ForegroundColor Gray
        Get-ChildItem -Path $script:LogRoot -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$LogRetentionDays) } |
            Remove-Item -Force -ErrorAction SilentlyContinue

        Get-ChildItem -Path $script:SnapshotRoot -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$LogRetentionDays) } |
            Remove-Item -Force -ErrorAction SilentlyContinue

            Write-Ok ('Old logs/snapshots older than ' + $LogRetentionDays + ' days cleaned up')
        } catch {
            Write-Warn ('Log/snapshot cleanup encountered an issue: ' + $_)
        }
    } else {
        Write-Info 'AuditOnly enabled. Log/snapshot cleanup skipped.'
    }

    Write-Host '  Checking for pending reboot...' -ForegroundColor Gray
    $pending = Test-PendingReboot
    $script:Context.PendingRebootAtStart = $pending.IsPending
    if ($pending.IsPending) {
        Write-Warn ('Pending reboot detected at start: ' + ($pending.Reasons -join ', '))
    } else {
        Write-Ok 'No pending reboot detected at start'
    }

    Write-Host ('  Script version: ' + $script:ScriptVersion) -ForegroundColor Gray
    Write-Host ('  Mode: ' + $Mode) -ForegroundColor Gray
    Write-Host ('  AuditOnly: ' + [string]$AuditOnly) -ForegroundColor Gray
    Write-Host ('  PromptForRiskyActions: ' + [string]$PromptForRiskyActions) -ForegroundColor Gray
    Write-Host ('  SkipWebLookup: ' + [string]$SkipWebLookup) -ForegroundColor Gray
    Write-BlankLine

    $preflightDetails = if ($AuditOnly) { 'Capabilities mapped, retention skipped, reboot state checked' } else { 'Capabilities mapped, retention applied, reboot state checked' }
    Add-SectionResult -Name 'Preflight' -Status 'Success' -Details $preflightDetails
}

function Export-InventorySnapshots {
    if (-not (Should-RunPhase 'Snapshots')) { return }

    Write-Section 'Exporting inventory snapshots...'
    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Inventory export skipped.'
        Add-SectionResult -Name 'Inventory Snapshots' -Status 'Audit' -Details 'Would export machine inventory and versions'
        return
    }

    $didInventory = $false
    $didWinget = $false

    if (-not $SkipInventory) {
        try {
            Write-BlankLine
            Write-Host '  Collecting system inventory...' -ForegroundColor Gray
            $sharedInventory = Get-SystemInventoryCached
            $computerSystem = $sharedInventory.ComputerSystem
            $bios = $sharedInventory.BIOS
            $baseBoard = $sharedInventory.BaseBoard
            $os = $sharedInventory.OperatingSystem
            $gpus = $sharedInventory.GPUs

            $inventory = [pscustomobject]@{
                Timestamp            = (Get-Date).ToString('s')
                ScriptVersion        = $script:ScriptVersion
                ComputerName         = $env:COMPUTERNAME
                IsAdmin              = $script:Context.IsAdmin
                PendingRebootAtStart = $script:Context.PendingRebootAtStart
                Manufacturer         = $computerSystem.Manufacturer
                Model                = $computerSystem.Model
                OSCaption            = $os.Caption
                OSVersion            = $os.Version
                OSBuildNumber        = $os.BuildNumber
                MotherboardVendor    = $baseBoard.Manufacturer
                MotherboardProduct   = $baseBoard.Product
                BIOSVersion          = $bios.SMBIOSBIOSVersion
                BIOSReleaseDate      = $bios.ReleaseDate
                GPUs                 = ($gpus | Select-Object -ExpandProperty Name) -join '; '
                DiskDrives           = (($sharedInventory.Disks | ForEach-Object { $_.Model + ' (' + $_.MediaType + ', ' + [math]::Round($_.Size/1GB) + ' GB, ' + $_.InterfaceType + ')' }) -join '; ')
                WingetPresent        = $script:Capabilities['winget']
                PythonPresent        = $script:Capabilities['python']
                DotnetPresent        = $script:Capabilities['dotnet']
                DotnetSdkPresent     = $(if ($script:Capabilities['dotnet']) { Test-DotNetSdkInstalled } else { $false })
                CargoPresent         = $script:Capabilities['cargo']
                PoetryPresent        = $script:Capabilities['poetry']
                UvPresent            = $script:Capabilities['uv']
                NpmPresent           = $script:Capabilities['npm']
                PnpmPresent          = $script:Capabilities['pnpm']
                YarnPresent          = $script:Capabilities['yarn']
                ChocoPresent         = $script:Capabilities['choco']
                ScoopPresent         = $script:Capabilities['scoop']
                PythonVersion        = $script:PythonEnvironment.version
                PythonExecutable     = $script:PythonTarget
                PythonEnvironment    = $script:PythonEnvironment.prefix
                WingetVersion        = (Get-CommandVersion -CommandName 'winget' -VersionScript { winget --version 2>$null })
            }

            $inventoryPath = Join-Path $script:SnapshotRoot ('inventory-' + $script:RunStamp + '.json')
            $inventory | ConvertTo-Json -Depth 5 | Set-Content -Path $inventoryPath -Encoding UTF8
            Write-Ok ('Inventory snapshot saved: ' + $inventoryPath)
            $didInventory = $true
        } catch {
            Write-Warn ('Inventory snapshot failed: ' + $_)
        }
    } else {
        Write-Host '  Inventory snapshot skipped by parameter' -ForegroundColor Gray
    }

    if (-not $SkipWingetExport) {
        $didWingetExport = $false
        $null = Invoke-IfCommandExists -CommandName 'winget' -MissingMessage 'winget not found; export skipped' -Action {
            try {
                Write-Host '  Exporting winget package list...' -ForegroundColor Gray
                $exportPath = Join-Path $script:SnapshotRoot ('winget-export-' + $script:RunStamp + '.json')
                $exportResult = Invoke-TimedExternalCommand -FilePath 'winget' -Arguments @('export','-o',$exportPath,'--accept-source-agreements')
                if ($exportResult.Success -and (Test-Path $exportPath)) {
                    Write-Ok ('winget export saved: ' + $exportPath)
                    $didWingetExport = $true
                } else {
                    Write-Warn 'winget export did not complete successfully'
                }
            } catch {
                Write-Warn ('winget export failed: ' + $_)
            }
        }
        $didWinget = $didWingetExport
    } else {
        Write-Host '  winget export skipped by parameter' -ForegroundColor Gray
    }

    if ($didInventory -or $didWinget) {
        Add-SectionResult -Name 'Inventory Snapshots' -Status 'Success' -Details 'Inventory and/or winget export written'
    } else {
        Add-SectionResult -Name 'Inventory Snapshots' -Status 'Partial' -Details 'No snapshots written or partially skipped'
    }
}

function Get-PackageVersionSnapshot {
    param([string]$Stage, [string]$Step)
    Write-Info ("Capturing $Stage package-version snapshot for '$Step'...")
    $providers = @(
        @{ Name='winget'; File='winget'; Args=@('list','--accept-source-agreements') },
        @{ Name='pip'; File='python'; Args=@('-m','pip','list','--format=json') },
        @{ Name='chocolatey'; File='choco'; Args=@('list','--local-only','--limit-output') },
        @{ Name='npm'; File='npm'; Args=@('list','-g','--depth=0','--json') },
        @{ Name='dotnet-tools'; File='dotnet'; Args=@('tool','list','--global') },
        @{ Name='cargo'; File='cargo'; Args=@('install','--list') },
        @{ Name='ollama'; File='ollama'; Args=@('list') }
    )
    $captured = @{}
    $providerJobs = @()
    foreach ($provider in $providers) {
        if (-not ($script:Capabilities.ContainsKey($provider.File) -and $script:Capabilities[$provider.File])) {
            Write-Host ("  Snapshot provider '$($provider.Name)' is unavailable; skipping.") -ForegroundColor DarkGray
            continue
        }
        if ($provider.Name -eq 'dotnet-tools' -and -not (Test-DotNetSdkInstalled)) {
            Write-Host "  Snapshot provider 'dotnet-tools' requires an SDK; runtime-only installation detected, skipping." -ForegroundColor DarkGray
            continue
        }
        $executable = if ($provider.Name -eq 'pip' -and $script:PythonTarget) { $script:PythonTarget } elseif ($script:CommandPaths.ContainsKey($provider.File)) { $script:CommandPaths[$provider.File] } else { $provider.File }
        Write-Info ("Starting $Stage snapshot provider '$($provider.Name)' concurrently")
        $job = Start-Job -ScriptBlock {
            param($ProviderName,$Executable,$CommandArguments)
            try {
                $output = (& $Executable @CommandArguments 2>&1 | Out-String).TrimEnd()
                $code = $LASTEXITCODE
                if ($null -eq $code) { $code = 0 }
                [pscustomobject]@{ Name=$ProviderName; Success=($code -eq 0); ExitCode=$code; Output=$output; Error='' }
            } catch {
                [pscustomobject]@{ Name=$ProviderName; Success=$false; ExitCode=$null; Output=''; Error=$_.Exception.Message }
            }
        } -ArgumentList @($provider.Name,$executable,(,$provider.Args))
        $providerJobs += [pscustomobject]@{ Provider=$provider; Job=$job }
    }
    if ($providerJobs.Count -gt 0) {
        Write-Info ("Waiting for $($providerJobs.Count) independent snapshot providers (shared timeout: ${SnapshotCommandTimeoutSeconds}s)...")
        $null = Wait-Job -Job @($providerJobs.Job) -Timeout ([math]::Min($SnapshotCommandTimeoutSeconds,$CommandTimeoutSeconds))
    }
    foreach ($entry in $providerJobs) {
        $provider = $entry.Provider
        if ($entry.Job.State -eq 'Completed') {
            $result = Receive-Job -Job $entry.Job -ErrorAction SilentlyContinue | Select-Object -Last 1
        } else {
            Stop-Job -Job $entry.Job -ErrorAction SilentlyContinue
            $result = [pscustomobject]@{ Success=$false; TimedOut=$true; ExitCode=$null; Output=''; Error="Timed out after $SnapshotCommandTimeoutSeconds seconds" }
        }
        Remove-Job -Job $entry.Job -Force -ErrorAction SilentlyContinue
        if (-not $result.PSObject.Properties['TimedOut']) { $result | Add-Member -NotePropertyName TimedOut -NotePropertyValue $false }
        if (-not $result.Success) {
            $reason = if ($result.TimedOut) { 'timed out' } elseif ($result.Error) { $result.Error } else { "exit $($result.ExitCode)" }
            Write-Warn ("Package-version provider '$($provider.Name)' failed: $reason. Continuing with the remaining providers.")
        }
        $captured[$provider.Name] = [pscustomobject]@{ ExitCode=$result.ExitCode; TimedOut=$result.TimedOut; Output=$result.Output; Error=$result.Error }
    }
    $snapshot = [pscustomobject]@{ Timestamp=(Get-Date).ToString('o'); Step=$Step; Stage=$Stage; Providers=$captured }
    $script:VersionSnapshots.Add($snapshot) | Out-Null
    # Persist on every capture so interrupted/rebooted runs retain the last
    # complete before/after record instead of waiting for finalization.
    $versionPath = Join-Path $script:SnapshotRoot ('package-versions-' + $script:RunStamp + '.json')
    $script:VersionSnapshots | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $versionPath -Encoding UTF8
    Write-Ok ("$Stage package-version snapshot complete for '$Step'")
    return $snapshot
}

function Save-ResumeState {
    param([string]$LastCompletedStep)
    if ($AuditOnly) { return }
    if (-not (Test-Path $script:StateRoot)) { New-Item -ItemType Directory -Path $script:StateRoot -Force | Out-Null }
    if ($LastCompletedStep -and $script:CompletedSteps -notcontains $LastCompletedStep) { $script:CompletedSteps.Add($LastCompletedStep) | Out-Null }
    [pscustomobject]@{
        SchemaVersion=2
        ScriptVersion=$script:ScriptVersion
        Updated=(Get-Date).ToString('o')
        Mode=$Mode
        Categories=$script:SelectedCategories
        CompletedSteps=@($script:CompletedSteps)
        SectionResults=@($script:SectionResults.ToArray())
    } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:ResumeFile -Encoding UTF8
}

function Import-ResumeState {
    if (-not $Resume -or -not (Test-Path $script:ResumeFile)) { return }
    try {
        $state = Get-Content -LiteralPath $script:ResumeFile -Raw | ConvertFrom-Json
        if ($state.SchemaVersion -ne 2) {
            Write-Warn 'Legacy checkpoint has no reliable outcomes; all selected steps will be checked again.'
            return
        }
        foreach ($item in @($state.SectionResults)) {
            if ($item.Status -eq 'Success' -and $state.CompletedSteps -contains $item.Name) {
                $script:CompletedSteps.Add([string]$item.Name) | Out-Null
                Add-SectionResult -Name $item.Name -Status Success -Details ('Previous run: ' + $item.Details)
            }
        }
        if ($state.Categories) { $script:SelectedCategories = @($state.Categories) }
        Write-Info ('Resuming after completed step: ' + $(if ($script:CompletedSteps.Count) { $script:CompletedSteps[$script:CompletedSteps.Count - 1] } else { 'none' }))
    } catch {
        Write-Warn ('Resume state could not be read; starting normally: ' + $_)
    }
}

function Invoke-UpdateStep {
    param([Parameter(Mandatory=$true)][string]$Name, [Parameter(Mandatory=$true)][scriptblock]$Action, [string]$Phase)
    if ($Phase -and -not (Should-RunPhase $Phase)) { return }
    if ($Resume -and $script:CompletedSteps -contains $Name) {
        Write-Info "Resume: skipping completed step '$Name'"
        return
    }
    Write-Info ("Beginning step '$Name'")
    $script:StepIndex++
    $script:ActiveStepNumber = $script:StepIndex
    try { & $Action }
    catch { Add-SectionResult -Name $Name -Status Failed -Details $_.Exception.Message }
    finally { $script:ActiveStepNumber = $null }
    $outcome = $script:SectionResults | Where-Object Name -eq $Name | Select-Object -First 1
    if ($outcome.Status -eq 'Success') {
        Save-ResumeState -LastCompletedStep $Name
        Write-Ok ("Step '$Name' finished")
    } else {
        $null = $script:CompletedSteps.Remove($Name)
        Save-ResumeState
        if ($outcome.Status -in @('Failed','Partial')) { Write-Warn ("Step '$Name' needs attention: " + $outcome.Details) }
        else { Write-Info ("Step '$Name' finished with status " + $outcome.Status) }
    }
}
