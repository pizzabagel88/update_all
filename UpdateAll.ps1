#requires -Version 5.1
<#
System Update Script v4.2.0
#>

[CmdletBinding()]
param(
    [ValidateSet('Fast','Full','Drivers','All')]
    [string]$Mode = 'All',

    [switch]$AuditOnly,
    [switch]$PromptForRiskyActions,
    [switch]$SkipVendorUtilities,
    [switch]$SkipSteam,
    [switch]$SkipWindowsUpdate,
    [switch]$SkipWebLookup,
    [switch]$SkipWingetExport,
    [switch]$SkipInventory,
    [switch]$SkipWSL,
    [switch]$SkipDefender,
    [switch]$SkipOllama,
    [switch]$SkipApt,
    [switch]$SkipPowerShellHelp,
    [switch]$SkipPowerShell7,
    [switch]$SkipDocker,
    [switch]$SkipHardware,
    [switch]$InteractiveMenu,
    [switch]$WhatNeedsUpdating,
    [switch]$Resume,
    [string]$PythonExecutable,
    [ValidateSet('All','Core','Packages','Tools','Windows','Snapshots','Hardware')]
    [string[]]$Categories = @('All'),
    [ValidateRange(10,86400)]
    [int]$CommandTimeoutSeconds = 1800,
    [ValidateRange(5,300)]
    [int]$SnapshotCommandTimeoutSeconds = 30,
    [ValidateRange(1,10)]
    [int]$NetworkRetryCount = 3,
    [switch]$NoPause,
    [ValidateRange(0,3650)]
    [int]$LogRetentionDays = 30
)

Import-Module (Join-Path $PSScriptRoot 'UpdateAll.Core.psm1') -Force -ErrorAction Stop
. (Join-Path $PSScriptRoot 'lib\Runtime.ps1')
. (Join-Path $PSScriptRoot 'lib\State.ps1')
. (Join-Path $PSScriptRoot 'lib\Packages.ps1')
. (Join-Path $PSScriptRoot 'lib\PythonUpdates.ps1')
. (Join-Path $PSScriptRoot 'lib\Hardware.ps1')
. (Join-Path $PSScriptRoot 'lib\SystemUpdates.ps1')
. (Join-Path $PSScriptRoot 'lib\Discovery.ps1')
. (Join-Path $PSScriptRoot 'lib\Plan.ps1')

$script:ScriptVersion = '4.2.0'
$script:OriginalAuditOnly = [bool]$AuditOnly
if ($WhatNeedsUpdating) { $AuditOnly = $true }
$ErrorActionPreference = 'Continue'
$script:StartTime = Get-Date
$script:LogRoot = Join-Path $env:USERPROFILE 'Desktop\Updater\logs'
$script:SnapshotRoot = Join-Path $env:USERPROFILE 'Desktop\Updater\snapshots'
$script:SectionResults = New-Object System.Collections.Generic.List[object]
$script:Capabilities = @{}
$script:CommandPaths = @{}
$script:PythonTarget = $null
$script:PythonEnvironment = $null
$script:InventoryCache = $null
$script:DotNetSdkPresent = $null
$script:WebResponseCache = @{}
$script:VersionSnapshots = New-Object System.Collections.Generic.List[object]
$script:SelectedCategories = @($Categories)
$script:CompletedSteps = New-Object System.Collections.Generic.List[string]
$script:StateRoot = Join-Path $env:LOCALAPPDATA 'UpdateAll'
$script:ResumeFile = Join-Path $script:StateRoot 'resume-state.json'
$script:Context = @{
    PendingRebootAtStart = $false
    PendingRebootAtEnd   = $false
    IsAdmin              = $false
}

$script:RunStamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$script:LogFile = if ($AuditOnly) { '(disabled in AuditOnly mode)' } else { Join-Path $script:LogRoot ('update-log-' + $script:RunStamp + '.txt') }

# AuditOnly is a true dry run: do not create directories, logs, snapshots, or
# delete retained files. Read-only capability and system-state checks still run.
if (-not $AuditOnly) {
    if (-not (Test-Path $script:LogRoot)) {
        New-Item -ItemType Directory -Path $script:LogRoot -Force | Out-Null
    }
    if (-not (Test-Path $script:SnapshotRoot)) {
        New-Item -ItemType Directory -Path $script:SnapshotRoot -Force | Out-Null
    }

    try {
        Start-Transcript -Path $script:LogFile -Force | Out-Null
    } catch {}
}

function Show-WhatNeedsUpdatingReport {
    Write-Section '[REPORT] Available updates (no changes will be made)...'
    $checks = @(
        @{ Name='WinGet'; File='winget'; Args=@('upgrade','--accept-source-agreements') },
        @{ Name='Python/pip'; File='python'; Args=@('-m','pip','list','--outdated','--format=columns') },
        @{ Name='Chocolatey'; File='choco'; Args=@('outdated','--limit-output') },
        @{ Name='npm'; File='npm'; Args=@('outdated','-g') },
        @{ Name='dotnet tools'; File='dotnet'; Args=@('tool','list','--global') },
        @{ Name='Windows Update'; File='powershell.exe'; Args=@('-NoProfile','-Command','Get-WindowsUpdate -MicrosoftUpdate -IgnoreReboot | Select-Object Title,KB,Size | Format-Table -AutoSize') }
    )
    $foundAny = $false
    foreach ($check in $checks) {
        if ($check.Name -eq 'Windows Update' -and -not (Get-Command Get-WindowsUpdate -ErrorAction SilentlyContinue)) { continue }
        $capabilityName = $check.File
        if ($check.Name -eq 'Python/pip') {
            if ($script:PythonTarget) { $check.File = $script:PythonTarget }
            $capabilityName = 'python'
        }
        if ($check.Name -ne 'Windows Update' -and -not ($script:Capabilities.ContainsKey($capabilityName) -and $script:Capabilities[$capabilityName])) { continue }
        Write-Host ('  ' + $check.Name + ':') -ForegroundColor Cyan
        $result = Invoke-CommandWithRetry -FilePath $check.File -Arguments $check.Args -MaxAttempts $NetworkRetryCount -TimeoutSeconds ([math]::Min(300,$CommandTimeoutSeconds))
        if ($result.Output) {
            Write-Host $result.Output
            $foundAny = $true
        } elseif ($result.Success) {
            Write-Host '    No updates reported.' -ForegroundColor Green
        } else {
            Write-Warn ('Check failed: ' + $(if ($result.Error) { $result.Error } else { 'exit ' + $result.ExitCode }))
        }
    }
    Add-SectionResult -Name 'What Needs Updating' -Status 'Audit' -Details $(if ($foundAny) { 'Available-update output shown above' } else { 'No providers reported available updates' })
}

function Finish-Up {
    Write-Section 'Final summary...'

    $script:Context.PendingRebootAtEnd = (Test-PendingReboot).IsPending
    $duration = New-TimeSpan -Start $script:StartTime -End (Get-Date)

    Write-Host ('  Log file: ' + $script:LogFile) -ForegroundColor Gray
    Write-Host ('  Run duration: ' + [int]$duration.TotalMinutes + ' min ' + $duration.Seconds + ' sec') -ForegroundColor Gray
    Write-Host ('  Pending reboot at start: ' + $script:Context.PendingRebootAtStart) -ForegroundColor Gray
    Write-Host ('  Pending reboot at end: ' + $script:Context.PendingRebootAtEnd) -ForegroundColor Gray

    if (-not $AuditOnly -and $script:VersionSnapshots.Count -gt 0) {
        $versionPath = Join-Path $script:SnapshotRoot ('package-versions-' + $script:RunStamp + '.json')
        $script:VersionSnapshots | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $versionPath -Encoding UTF8
        Write-Host ('  Package versions: ' + $versionPath) -ForegroundColor Gray
    }

    Write-BlankLine

    $statusOrder = @('Failed','Partial','ExpectedLimit','Skipped','Audit','Success')
    foreach ($status in $statusOrder) {
        $items = @($script:SectionResults | Where-Object { $_.Status -eq $status })
        if ($items.Count -gt 0) {
            Write-Host ('  ' + $status + ': ' + $items.Count) -ForegroundColor Gray
            foreach ($item in $items) {
                Write-Host ('    - ' + $item.Name + ' :: ' + $item.Details) -ForegroundColor DarkGray
            }
        }
    }

    Write-BlankLine
    Write-Host '========================================' -ForegroundColor Cyan
    Write-Host ('Update Script v' + $script:ScriptVersion + ' Completed') -ForegroundColor Cyan
    Write-Host '========================================' -ForegroundColor Cyan

    $failedCount = @($script:SectionResults | Where-Object { $_.Status -in @('Failed','Partial') }).Count
    $script:ExitCode = if ($failedCount -gt 0) { 1 } else { 0 }
    if (-not $AuditOnly -and $script:ExitCode -eq 0 -and -not $script:Context.PendingRebootAtEnd) {
        Remove-Item -LiteralPath $script:ResumeFile -Force -ErrorAction SilentlyContinue
    } elseif (-not $AuditOnly -and $script:Context.PendingRebootAtEnd) {
        Write-Info "A reboot is pending. After rebooting, use -Resume to retry unfinished steps; successful steps are retained."
    }
}

function Show-UsageHints {
    Write-Section 'Usage hints...'
    Write-Host '  Examples:' -ForegroundColor Gray
    Write-Host '    .\UpdateAll.ps1' -ForegroundColor DarkGray
    Write-Host '    .\UpdateAll.ps1 -Mode Fast' -ForegroundColor DarkGray
    Write-Host '    .\UpdateAll.ps1 -Mode Full -PromptForRiskyActions' -ForegroundColor DarkGray
    Write-Host '    .\UpdateAll.ps1 -AuditOnly -NoPause' -ForegroundColor DarkGray
    Write-Host '    .\UpdateAll.ps1 -Mode Drivers -SkipSteam' -ForegroundColor DarkGray
    Write-Host '    .\UpdateAll.ps1 -WhatNeedsUpdating -NoPause' -ForegroundColor DarkGray
    Write-Host '    .\UpdateAll.ps1 -InteractiveMenu' -ForegroundColor DarkGray
    Write-Host '    .\UpdateAll.ps1 -Resume' -ForegroundColor DarkGray
}

Start-Sleep -Seconds 1
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ('Starting System Update Script v' + $script:ScriptVersion) -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan

Select-UpdateCategories
Import-ResumeState
Initialize-Capabilities

if ($WhatNeedsUpdating) {
    Show-WhatNeedsUpdatingReport
    Report-SystemState
} else {
    $steps = @(Get-UpdatePlan)
    $script:StepTotal = $steps.Count
    $script:StepIndex = 0
    $captureVersions = -not $AuditOnly -and @($steps | Where-Object { $_.Phase -in @('Packages','Tools') }).Count -gt 0
    $capturedInitial = $false
    $hardwareCacheReady = $false
    foreach ($step in $steps) {
        if ($captureVersions -and -not $capturedInitial -and $step.Phase -ne 'Snapshots') {
            $null = Get-PackageVersionSnapshot -Stage Initial -Step 'Full run'
            $capturedInitial = $true
        }
        if ($step.Phase -eq 'Hardware' -and -not $hardwareCacheReady) {
            Initialize-HardwareWebCache
            $hardwareCacheReady = $true
        }
        Invoke-UpdateStep -Name $step.Name -Phase $step.Phase -Action $step.Action
    }
    if ($capturedInitial) { $null = Get-PackageVersionSnapshot -Stage Final -Step 'Full run' }

}
Finish-Up
Show-UsageHints
if (-not $AuditOnly) { try { Stop-Transcript | Out-Null } catch {} }

if (-not $NoPause -and [Environment]::UserInteractive) {
    Write-BlankLine
    Write-Host 'Press any key to exit...' -ForegroundColor Cyan
    try {
        $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
    } catch {
        # Hosts without RawUI (for example CI and redirected shells) must exit cleanly.
    }
}

exit $script:ExitCode
