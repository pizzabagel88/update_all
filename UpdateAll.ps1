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

function Find-CommandExecutable {
    param([string]$CommandName)

    # First try Get-Command
    $cmd = Get-Command $CommandName -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }

    # Special handling for winget - search WindowsApps
    if ($CommandName -eq 'winget') {
        $aliasPath = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
        if (Test-Path $aliasPath) { return $aliasPath }
        $wingetPath = Get-ChildItem -Path "C:\Program Files\WindowsApps" -Filter "winget.exe" -Recurse -ErrorAction SilentlyContinue |
            Select-Object -First 1 -ExpandProperty FullName
        if ($wingetPath) {
            return $wingetPath
        }
    }

    # PowerShell 7.6+ is commonly installed as MSIX. Its App Execution Alias
    # can be disabled even though the package and executable are present.
    if ($CommandName -eq 'pwsh') {
        try {
            $pwshPackage = Get-AppxPackage -Name Microsoft.PowerShell -ErrorAction SilentlyContinue |
                Sort-Object Version -Descending | Select-Object -First 1
            if ($pwshPackage) {
                $pwshPath = Join-Path $pwshPackage.InstallLocation 'pwsh.exe'
                if (Test-Path $pwshPath) { return $pwshPath }
            }
        } catch {}
    }

    # Special handling for ollama - search common locations
    if ($CommandName -eq 'ollama') {
        $ollamaPaths = @(
            "$env:LOCALAPPDATA\Programs\Ollama\ollama.exe",
            "$env:USERPROFILE\AppData\Local\Programs\Ollama\ollama.exe",
            "C:\Program Files\Ollama\ollama.exe",
            "C:\Program Files (x86)\Ollama\ollama.exe"
        )
        foreach ($path in $ollamaPaths) {
            if (Test-Path $path) {
                return $path
            }
        }
    }

    return $null
}

function Write-BlankLine {
    Write-Host ''
}

function Write-Section {
    param([string]$Text)
    Write-BlankLine
    $timestamp = Get-Date -Format 'HH:mm:ss'
    Write-Host "[$timestamp] $Text" -ForegroundColor Yellow
}

function Write-Ok {
    param([string]$Text)
    Write-Host ('[OK] ' + $Text) -ForegroundColor Green
}

function Write-Warn {
    param([string]$Text)
    Write-Host ('[WARN] ' + $Text) -ForegroundColor Yellow
}

function Write-ExpectedWarn {
    param([string]$Text)
    Write-Host ('[WARN-EXPECTED] ' + $Text) -ForegroundColor DarkYellow
}

function Write-Info {
    param([string]$Text)
    Write-Host ('[INFO] ' + $Text) -ForegroundColor Cyan
}

function Write-Err {
    param([string]$Text)
    Write-Host ('[ERR] ' + $Text) -ForegroundColor Red
}

function Add-SectionResult {
    param(
        [string]$Name,
        [ValidateSet('Success','Partial','Skipped','ExpectedLimit','Failed','Audit')]
        [string]$Status,
        [string]$Details = ''
    )

    $existing = $script:SectionResults | Where-Object { $_.Name -eq $Name } | Select-Object -First 1
    if ($existing) {
        $existing.Status = $Status
        $existing.Details = $Details
    } else {
        $script:SectionResults.Add([pscustomobject]@{
            Name    = $Name
            Status  = $Status
            Details = $Details
        }) | Out-Null
    }
}

function ConvertTo-NativeArgument {
    param([AllowEmptyString()][string]$Value)
    if ($Value -notmatch '[\s"]') { return $Value }
    return ('"' + ($Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"')
}

function Invoke-TimedExternalCommand {
    param(
        [Parameter(Mandatory=$true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [int]$TimeoutSeconds = $CommandTimeoutSeconds,
        [string]$Activity = ''
    )

    if ($script:CommandPaths.ContainsKey($FilePath)) {
        $actualPath = $script:CommandPaths[$FilePath]
    } else {
        $resolved = Get-Command $FilePath -ErrorAction SilentlyContinue | Select-Object -First 1
        $actualPath = if ($resolved -and $resolved.Source) { $resolved.Source } else { $FilePath }
    }
    $actualArgs = @($Arguments)
    $extension = [IO.Path]::GetExtension($actualPath)

    if ($extension -in @('.cmd','.bat')) {
        $actualArgs = @('/d','/s','/c',(('"' + $actualPath + '" ') + (($Arguments | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' ')))
        $actualPath = $env:ComSpec
    } elseif ($extension -eq '.ps1') {
        $actualArgs = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$actualPath) + $Arguments
        $actualPath = (Get-Command powershell.exe -ErrorAction Stop).Source
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $actualPath
    $psi.Arguments = (($actualArgs | ForEach-Object { ConvertTo-NativeArgument ([string]$_) }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi

    try {
        $displayName = if ($Activity) { $Activity } else { $FilePath }
        Write-Info ("Starting $displayName (timeout: ${TimeoutSeconds}s, executable: $actualPath)")
        if (-not $process.Start()) { throw "Could not start $FilePath" }
        Write-Host ("  [PID $($process.Id)] $displayName is running...") -ForegroundColor DarkGray
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $stopwatch = [Diagnostics.Stopwatch]::StartNew()
        $nextAnnouncement = 15
        while (-not $process.WaitForExit(1000)) {
            if ($stopwatch.Elapsed.TotalSeconds -ge $TimeoutSeconds) { break }
            if ($stopwatch.Elapsed.TotalSeconds -ge $nextAnnouncement) {
                Write-Info ("Still waiting for $displayName (PID $($process.Id), $([int]$stopwatch.Elapsed.TotalSeconds)s elapsed)...")
                $nextAnnouncement += 15
            }
        }
        if (-not $process.HasExited) {
            Write-Warn ("$displayName exceeded its ${TimeoutSeconds}s timeout; terminating PID $($process.Id) and its child processes")
            try {
                & $env:SystemRoot\System32\taskkill.exe /PID $process.Id /T /F 2>&1 | Out-Null
            } catch {
                try { $process.Kill() } catch {}
            }
            $null = $process.WaitForExit(5000)
            return [pscustomobject]@{ Success=$false; TimedOut=$true; ExitCode=$null; Output=''; Error="Timed out after $TimeoutSeconds seconds" }
        }
        $stdout = $stdoutTask.Result
        $stderr = $stderrTask.Result
        Write-Info ("Finished $displayName (exit $($process.ExitCode), $([math]::Round($stopwatch.Elapsed.TotalSeconds,1))s)")
        return [pscustomobject]@{
            Success = ($process.ExitCode -eq 0)
            TimedOut = $false
            ExitCode = $process.ExitCode
            Output = $stdout.TrimEnd()
            Error = $stderr.TrimEnd()
        }
    } catch {
        return [pscustomobject]@{ Success=$false; TimedOut=$false; ExitCode=$null; Output=''; Error=$_.Exception.Message }
    } finally {
        $process.Dispose()
    }
}

function Invoke-CommandWithRetry {
    param(
        [Parameter(Mandatory=$true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [int]$MaxAttempts = 1,
        [int]$TimeoutSeconds = $CommandTimeoutSeconds
    )
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $result = Invoke-TimedExternalCommand -FilePath $FilePath -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds
        $result | Add-Member -NotePropertyName Attempts -NotePropertyValue $attempt -Force
        if ($result.Success -or $attempt -eq $MaxAttempts) { return $result }
        $delay = [math]::Min(30, [math]::Pow(2, $attempt - 1))
        Write-Warn "Command failed; retrying in $delay second(s) ($attempt/$MaxAttempts): $FilePath"
        Start-Sleep -Seconds $delay
    }
}

function Invoke-WebRequestWithRetry {
    param([Parameter(Mandatory=$true)][string]$Uri, [int]$TimeoutSec = 30)
    if ($script:WebResponseCache.ContainsKey($Uri)) { return $script:WebResponseCache[$Uri] }
    for ($attempt = 1; $attempt -le $NetworkRetryCount; $attempt++) {
        try {
            $response = Invoke-WebRequest -Uri $Uri -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop
            $script:WebResponseCache[$Uri] = $response
            return $response
        } catch {
            if ($attempt -eq $NetworkRetryCount) { throw }
            $delay = [math]::Min(30, [math]::Pow(2, $attempt - 1))
            Write-Warn "Network request failed; retrying in $delay second(s): $Uri"
            Start-Sleep -Seconds $delay
        }
    }
}

function Test-IsAdmin {
    return ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-ExternalCommand {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [string]$SuccessMessage,
        [string]$FailurePrefix,
        [switch]$AllowNonZero
    )

    try {
        $commandResult = Invoke-CommandWithRetry -FilePath $FilePath -Arguments $Arguments -MaxAttempts $NetworkRetryCount
        if ($commandResult.Output) { Write-Host $commandResult.Output }
        $exitCode = $commandResult.ExitCode

        if ($AllowNonZero -or $commandResult.Success) {
            if ($SuccessMessage) { Write-Ok $SuccessMessage }
            return [pscustomobject]@{
                Success  = $true
                ExitCode = $exitCode
            }
        }

        $failureDetail = if ($commandResult.TimedOut) { $commandResult.Error } elseif ($commandResult.Error) { $commandResult.Error } else { 'exit code ' + $exitCode }
        Write-Err ($FailurePrefix + ' (' + $failureDetail + ')')
        return [pscustomobject]@{
            Success  = $false
            ExitCode = $exitCode
        }
    } catch {
        Write-Err ($FailurePrefix + ' ' + $_)
        return [pscustomobject]@{
            Success  = $false
            ExitCode = $null
        }
    }
}

function Invoke-IfCommandExists {
    param(
        [string]$CommandName,
        [scriptblock]$Action,
        [string]$MissingMessage
    )

    $commandExists = $false
    if ($script:Capabilities.ContainsKey($CommandName) -and $script:Capabilities[$CommandName]) {
        $commandExists = $true
    }

    if ($commandExists) {
        # If we have a stored full path, temporarily add it to PATH for the action
        $originalPath = $env:PATH
        if ($script:CommandPaths.ContainsKey($CommandName)) {
            $cmdDir = Split-Path $script:CommandPaths[$CommandName] -Parent
            $env:PATH = "$cmdDir;$env:PATH"
        }
        try {
            & $Action
        } finally {
            $env:PATH = $originalPath
        }
        return $true
    } else {
        if ($MissingMessage) {
            Write-Host ('  ' + $MissingMessage) -ForegroundColor Gray
        }
        return $false
    }
}

function Test-DotNetSdkInstalled {
    if ($null -ne $script:DotNetSdkPresent) { return [bool]$script:DotNetSdkPresent }
    try {
        $dotnetSdk = & dotnet --list-sdks 2>$null
        if ($LASTEXITCODE -ne 0) { $script:DotNetSdkPresent = $false; return $false }
        if (-not $dotnetSdk) { $script:DotNetSdkPresent = $false; return $false }
        $sdkLines = @($dotnetSdk | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        $script:DotNetSdkPresent = ($sdkLines.Count -gt 0)
        return [bool]$script:DotNetSdkPresent
    } catch {
        $script:DotNetSdkPresent = $false
        return $false
    }
}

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

function Get-CommandVersion {
    param(
        [string]$CommandName,
        [scriptblock]$VersionScript
    )

    if (-not ($script:Capabilities.ContainsKey($CommandName) -and $script:Capabilities[$CommandName])) {
        return $null
    }

    try {
        $result = & $VersionScript
        if ($result) {
            return (($result | Select-Object -First 1).ToString()).Trim()
        }
    } catch {}
    return $null
}

function Initialize-Capabilities {
    Write-Section '[0/20] Preflight checks, capability map, and housekeeping...'

    $script:Context.IsAdmin = Test-IsAdmin
    if ($script:Context.IsAdmin) {
        Write-Ok 'Running as administrator'
    } else {
        Write-Warn 'Not running as administrator'
    }

    Write-Host '  Checking for installed commands...' -ForegroundColor Gray
    foreach ($cmd in @('winget','python','pipx','choco','scoop','npm','pnpm','yarn','dotnet','cargo','poetry','uv','wsl','ollama','docker','pwsh')) {
        $cmdPath = Find-CommandExecutable -CommandName $cmd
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

    Write-Section '[1/20] Exporting inventory snapshots...'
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
                PythonVersion        = (Get-CommandVersion -CommandName 'python' -VersionScript { python --version 2>&1 })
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

function Update-WingetPackages {
    if (-not (Should-RunPhase 'Packages')) { return }

    Write-Section '[2/20] Updating WinGet sources and packages...'
    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would run winget source update, self-update, and upgrade --all.'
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
        $upgradeResult = Invoke-CommandWithRetry -FilePath 'winget' -Arguments @('list','--upgrade-available','--accept-source-agreements') -MaxAttempts $NetworkRetryCount
        $upgradeList = $upgradeResult.Output -split "`r?`n"
        if ($upgradeResult.Success -and $upgradeList) {
            $packageLines = @($upgradeList | Select-Object -Skip 2 | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            # Filter out summary lines that don't look like package entries
            $packageLines = @($packageLines | Where-Object { $_ -notmatch '^\d+\s+upgrades? available' })
            $packageCount = $packageLines.Count
            if ($packageCount -gt 0) {
                Write-Host "  Found $packageCount packages available for upgrade:" -ForegroundColor Cyan
                foreach ($line in $packageLines) {
                    Write-Host "    - $line" -ForegroundColor Gray
                }
                Write-Host '  Upgrading packages individually so one installer cannot block the rest...' -ForegroundColor Cyan

                foreach ($line in $packageLines) {
                    # Parse from the stable right-hand columns. WinGet may leave
                    # only one space before the ID when the display name is long.
                    # IDs from the Microsoft Store are product IDs such as
                    # XP89DCGQ3K6VLD and do not necessarily contain a dot.
                    $match = [regex]::Match($line, '^(.+?)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s*$')
                    if (-not $match.Success) {
                        Write-Warn ("Could not parse WinGet package row; skipped: $line")
                        continue
                    }
                    $packageName = $match.Groups[1].Value.Trim()
                    $packageId = $match.Groups[2].Value.Trim()

                    if ($packageId -eq 'Microsoft.VisualStudioCode' -and (Get-Process -Name 'Code' -ErrorAction SilentlyContinue)) {
                        Write-Warn 'Visual Studio Code is running; its update is deferred until Code is closed.'
                        $actions.Add([pscustomobject]@{ Name=$packageName; Success=$true; Deferred=$true; ExitCode=$null }) | Out-Null
                        continue
                    }

                    Write-Host ("  Updating $packageName ($packageId)...") -ForegroundColor Gray
                    $packageResult = Invoke-TimedExternalCommand -FilePath 'winget' -Arguments @('upgrade','--id',$packageId,'--exact','--include-unknown','--accept-source-agreements','--accept-package-agreements','--silent')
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

function Update-PythonPackages {
    if (-not (Should-RunPhase 'Packages')) { return }

    Write-Section '[3/20] Updating pip and Python packages...'
    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would upgrade pip and inspect outdated Python packages.'
        Add-SectionResult -Name 'Python Packages' -Status 'Audit' -Details 'Would run pip upgrade and pip list --outdated'
        return
    }

    $commandPresent = $false
    $commandPresent = Invoke-IfCommandExists -CommandName 'python' -MissingMessage 'python not found (skipped)' -Action {
        $result = [pscustomobject]@{
            PipUpdated      = $false
            CheckSucceeded  = $false
            UpdatedPackages = 0
            Errors          = New-Object System.Collections.Generic.List[string]
            HadRetries      = $false
            OutdatedCount   = 0
            HealthWarnings  = New-Object System.Collections.Generic.List[string]
        }

        Write-Host '  Checking Python environment health...' -ForegroundColor Gray
        $pipCheck = Invoke-TimedExternalCommand -FilePath 'python' -Arguments @('-m','pip','check') -TimeoutSeconds ([math]::Min(120,$CommandTimeoutSeconds)) -Activity 'pip dependency check'
        if ($pipCheck.Success) {
            Write-Ok 'Python dependency check passed'
        } else {
            $detail = (($pipCheck.Output + "`n" + $pipCheck.Error).Trim())
            if (-not $detail) { $detail = 'pip check failed' }
            Write-Warn ('Python dependency issues detected: ' + $detail)
            $result.HealthWarnings.Add('pip dependency check reported issues') | Out-Null
        }
        try {
            $invalidDistributions = @(Get-ChildItem -Path @(
                (Join-Path $env:APPDATA 'Python\Python*\site-packages\~*'),
                (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python*\Lib\site-packages\~*')
            ) -Force -ErrorAction SilentlyContinue)
            if ($invalidDistributions.Count -gt 0) {
                $names = ($invalidDistributions | Select-Object -ExpandProperty Name -Unique) -join ', '
                Write-Warn "Invalid pip distribution remnants detected: $names"
                Write-Host '  These are reported only; remove them manually after confirming no install is active.' -ForegroundColor DarkGray
                $result.HealthWarnings.Add("invalid distribution remnants: $names") | Out-Null
            }
        } catch {}

        try {
            Write-Host '  Upgrading pip...' -ForegroundColor Gray
            $pipCommand = Invoke-CommandWithRetry -FilePath 'python' -Arguments @('-m','pip','install','--upgrade','pip') -MaxAttempts $NetworkRetryCount
            if ($pipCommand.Attempts -gt 1) {
                $result.HadRetries = $true
            }
            $pipExit = $pipCommand.ExitCode
            if ($pipCommand.Success) {
                Write-Ok 'pip updated'
                $result.PipUpdated = $true
            } else {
                Write-Err ('pip update failed (exit code ' + $pipExit + ')')
                $result.Errors.Add('pip update failed') | Out-Null
            }
        } catch {
            Write-Err ('pip update failed: ' + $_)
            $result.Errors.Add('pip update exception') | Out-Null
        }

        try {
            Write-BlankLine
            Write-Host '  Checking for outdated Python packages...' -ForegroundColor Gray
            $pipListCommand = Invoke-CommandWithRetry -FilePath 'python' -Arguments @('-m','pip','list','--outdated','--format=json') -MaxAttempts $NetworkRetryCount
            $json = $pipListCommand.Output
            if ($pipListCommand.Success) {
                $result.CheckSucceeded = $true

                $text = ($json | Out-String).Trim()
                if ([string]::IsNullOrWhiteSpace($text) -or $text -eq '[]') {
                    Write-Ok 'No outdated Python packages found'
                    Write-BlankLine
                    $result.OutdatedCount = 0
                } else {
                    $parsed = $text | ConvertFrom-Json -ErrorAction Stop
                    $packages = @()

                    if ($parsed -is [System.Array]) {
                        $packages = @($parsed)
                    } elseif ($parsed) {
                        $packages = @($parsed)
                    }

                    $toUpdate = @($packages | Where-Object {
                        $_ -and
                        $_.PSObject.Properties.Match('name').Count -gt 0 -and
                        -not [string]::IsNullOrWhiteSpace([string]$_.name)
                    })

                    $result.OutdatedCount = $toUpdate.Count

                    if ($toUpdate.Count -eq 0) {
                        Write-Ok 'No outdated Python packages found'
                    } else {
                        Write-Host ("  Updating $($toUpdate.Count) packages with dependency validation...") -ForegroundColor Gray
                        foreach ($package in $toUpdate) {
                            $pkgName = [string]$package.name
                            $oldVersion = [string]$package.version
                            $packageResult = Invoke-CommandWithRetry -FilePath 'python' -Arguments @('-m','pip','install','--upgrade',$pkgName) -MaxAttempts $NetworkRetryCount
                            if (-not $packageResult.Success) {
                                $result.Errors.Add("Failed: $pkgName") | Out-Null
                                continue
                            }
                            $validation = Invoke-TimedExternalCommand -FilePath 'python' -Arguments @('-m','pip','check') -TimeoutSeconds ([math]::Min(120,$CommandTimeoutSeconds)) -Activity "dependency validation after $pkgName"
                            if ($validation.Success) {
                                $result.UpdatedPackages++
                                Write-Ok "$pkgName updated without dependency conflicts"
                            } else {
                                Write-ExpectedWarn "$pkgName update introduced a dependency conflict; restoring $oldVersion."
                                $rollback = Invoke-TimedExternalCommand -FilePath 'python' -Arguments @('-m','pip','install','--force-reinstall',("$pkgName==$oldVersion")) -Activity "rollback $pkgName"
                                if (-not $rollback.Success) { $result.Errors.Add("Rollback failed: $pkgName") | Out-Null }
                            }
                        }
                    }
                }
            } else {
                Write-Err 'Failed to check for outdated Python packages'
                $result.Errors.Add('outdated package enumeration failed') | Out-Null
            }
        } catch {
            Write-Err ('Python package update failed: ' + $_)
            $result.Errors.Add('Python package update exception') | Out-Null
        }

        # Report final health, not transient problems that a package operation
        # repaired or safely rolled back during this run.
        $result.HealthWarnings.Clear()
        $finalInvalidDistributions = @(Get-ChildItem -Path @(
            (Join-Path $env:APPDATA 'Python\Python*\site-packages\~*'),
            (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python*\Lib\site-packages\~*')
        ) -Force -ErrorAction SilentlyContinue)
        if ($finalInvalidDistributions.Count -gt 0) {
            $finalNames = ($finalInvalidDistributions | Select-Object -ExpandProperty Name -Unique) -join ', '
            $result.HealthWarnings.Add("invalid distribution remnants: $finalNames") | Out-Null
        }
        $finalPipCheck = Invoke-TimedExternalCommand -FilePath 'python' -Arguments @('-m','pip','check') -TimeoutSeconds ([math]::Min(120,$CommandTimeoutSeconds)) -Activity 'final pip dependency check'
        if ($finalPipCheck.Success) {
            Write-Ok 'Final Python dependency check passed'
        } else {
            $result.HealthWarnings.Add('final pip dependency check reported issues') | Out-Null
            Write-Warn (($finalPipCheck.Output + "`n" + $finalPipCheck.Error).Trim())
        }

        $script:PythonSectionResult = $result
    }

    if ($script:Capabilities['pipx']) {
        Write-Host '  Updating pipx-managed applications...' -ForegroundColor Gray
        $pipxResult = Invoke-TimedExternalCommand -FilePath 'pipx' -Arguments @('upgrade-all') -Activity 'pipx applications'
        if ($pipxResult.Success) { Write-Ok 'pipx-managed applications updated' }
        else { Write-Warn ('pipx update failed: ' + $(if ($pipxResult.Error) { $pipxResult.Error } else { 'exit ' + $pipxResult.ExitCode })) }
    }

    if (-not $commandPresent) {
        Add-SectionResult -Name 'Python Packages' -Status 'Skipped' -Details 'python not installed'
        return
    }

    $result = $script:PythonSectionResult
    Remove-Variable -Name PythonSectionResult -Scope Script -ErrorAction SilentlyContinue

    if (-not $result) {
        Add-SectionResult -Name 'Python Packages' -Status 'Failed' -Details 'python present, but no result object was produced'
        return
    }

    if ($result.PipUpdated -and $result.CheckSucceeded -and $result.Errors.Count -eq 0 -and $result.HealthWarnings.Count -eq 0) {
        if ($result.HadRetries) {
            Add-SectionResult -Name 'Python Packages' -Status 'Success' -Details ('pip updated after transient retries; package updates applied: ' + $result.UpdatedPackages)
        } else {
            Add-SectionResult -Name 'Python Packages' -Status 'Success' -Details ('pip updated; package updates applied: ' + $result.UpdatedPackages)
        }
    } elseif ($result.PipUpdated -or $result.CheckSucceeded) {
        $issues = @($result.Errors) + @($result.HealthWarnings)
        Add-SectionResult -Name 'Python Packages' -Status 'Partial' -Details (($issues -join '; ') + '; packages updated: ' + $result.UpdatedPackages)
    } else {
        Add-SectionResult -Name 'Python Packages' -Status 'Failed' -Details 'python present, but pip update and package enumeration failed'
    }
}

function Update-WindowsAndDrivers {
    if (-not (Should-RunPhase 'Windows') -or $SkipWindowsUpdate) { return }

    Write-Section '[4/20] Updating Windows, Microsoft Update, and drivers...'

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

function Update-CommonPackageManagers {
    if (-not (Should-RunPhase 'Packages')) { return }

    Write-Section '[5/20] Updating Chocolatey, Scoop, npm, pnpm, and Yarn...'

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

    Write-Section '[6/20] Updating .NET and Rust tooling...'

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

    Write-Section '[7/20] Updating Poetry and uv if present...'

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

function Update-Steam {
    if (-not (Should-RunPhase 'Hardware') -or $SkipSteam) { return }

    Write-Section '[8/20] Checking Steam...'

    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would locate and launch Steam with -silent.'
        Add-SectionResult -Name 'Steam' -Status 'Audit' -Details 'Would launch Steam for update checks'
        return
    }

    try {
        $steamPaths = @()
        if ($env:ProgramFiles) { $steamPaths += (Join-Path $env:ProgramFiles 'Steam\steam.exe') }
        if (${env:ProgramFiles(x86)}) { $steamPaths += (Join-Path ${env:ProgramFiles(x86)} 'Steam\steam.exe') }
        $steamPath = $steamPaths | Where-Object { Test-Path $_ } | Select-Object -First 1

        if ($steamPath) {
            if (-not (Confirm-RiskyAction -Prompt 'Launch Steam for background update checks?' -DefaultNo)) {
                Write-Host '  Steam launch skipped by user choice' -ForegroundColor Gray
                Add-SectionResult -Name 'Steam' -Status 'Skipped' -Details 'Skipped by prompt'
                return
            }
            Write-Host '  Steam found. Starting Steam to check for updates...' -ForegroundColor Gray
            Start-Process -FilePath $steamPath -ArgumentList '-silent' -NoNewWindow
            Write-Ok 'Steam launched for background update checks'
            Add-SectionResult -Name 'Steam' -Status 'Success' -Details 'Steam launched'
        } else {
            Write-Host '  Steam not found (skipped)' -ForegroundColor Gray
            Add-SectionResult -Name 'Steam' -Status 'Skipped' -Details 'Steam not installed'
        }
    } catch {
        Write-Err ('Steam update failed: ' + $_)
        Add-SectionResult -Name 'Steam' -Status 'Failed' -Details $_.ToString()
    }
}

function Update-VendorUtilities {
    if (-not (Should-RunPhase 'Hardware') -or $SkipVendorUtilities) { return }

    Write-Section '[9/20] Launching vendor update utilities if installed...'

    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would detect and launch installed vendor utilities.'
        Add-SectionResult -Name 'Vendor Utilities' -Status 'Audit' -Details 'Would launch installed vendor tools'
        return
    }

    if (-not (Confirm-RiskyAction -Prompt 'Launch installed vendor utilities?' -DefaultNo)) {
        Write-Host '  Vendor utilities skipped by user choice' -ForegroundColor Gray
        Add-SectionResult -Name 'Vendor Utilities' -Status 'Skipped' -Details 'Skipped by prompt'
        return
    }

    Write-Host '  Scanning for vendor utilities...' -ForegroundColor Gray
    Write-BlankLine
    $candidates = @(
        @{ Name='Dell Command Update'; Paths=@('C:\Program Files\Dell\CommandUpdate\dcu-cli.exe'); Args=@('/applyUpdates','-silent'); Match=$null },
        @{ Name='HP Image Assistant'; Paths=@('C:\SWSetup\HPIA\HPImageAssistant.exe','C:\Program Files\HP\HPIA\HPImageAssistant.exe'); Args=@('/Operation:Analyze','/Action:Install','/Silent'); Match=$null },
        @{ Name='HP Support Assistant'; Paths=@('C:\Program Files (x86)\HP\HP Support Framework\HPSF.exe'); Args=@(); Match=$null },
        @{ Name='Lenovo System Update'; Paths=@('C:\Program Files (x86)\Lenovo\System Update\tvsu.exe'); Args=@('/CM','-search','A','-action','INSTALL','-includerebootpackages','1'); Match=$null },
        @{ Name='Framework Driver Bundle'; Paths=@('C:\Program Files\Framework\Framework Laptop Driver Bundle\FrameworkDriverBundle.exe'); Args=@(); Match=$null },
        @{ Name='MyASUS'; Paths=@('C:\Program Files (x86)\ASUS\MyASUS\MyASUS.exe'); Args=@(); Match=$null },
        @{ Name='MSI Center'; Paths=@('C:\Program Files (x86)\MSI\One Dragon Center\OneDragonCenter.exe','C:\Program Files\MSI\MSI Center\MSI.CentralServer.exe'); Args=@(); Match=$null },
        @{ Name='Gigabyte Control Center'; Paths=@('C:\Program Files\GIGABYTE\Control Center\GCC.exe'); Args=@(); Match=$null },
        @{ Name='TEAMGROUP SSD ToolBox'; Paths=@('C:\Program Files\TEAMGROUP\SSD ToolBox\SSDToolBox.exe','C:\Program Files (x86)\TEAMGROUP\SSD ToolBox\SSDToolBox.exe'); Args=@(); Match=$null },
        @{ Name='Samsung Magician'; Paths=@('C:\Program Files\Samsung\Samsung Magician\SamsungMagician.exe','C:\Program Files (x86)\Samsung\Samsung Magician\SamsungMagician.exe'); Args=@(); Match=$null },
        @{ Name='Western Digital Dashboard'; Paths=@('C:\Program Files\Western Digital\SSD Dashboard\WD SSD Dashboard.exe'); Args=@(); Match=$null },
        @{ Name='Crucial Storage Executive'; Paths=@('C:\Program Files\Crucial\Crucial Storage Executive\StorageExecutive.exe'); Args=@(); Match=$null },
        @{ Name='Kingston SSD Manager'; Paths=@('C:\Program Files\Kingston\SSD Manager\SSDManager.exe','C:\Program Files (x86)\Kingston\SSD Manager\SSDManager.exe'); Args=@(); Match=$null },
        @{ Name='Solidigm Storage Tool'; Paths=@('C:\Program Files\Solidigm\Solidigm Storage Tool\Solidigm.UI.exe'); Args=@(); Match=$null },
        @{ Name='Intel Driver and Support Assistant'; Paths=@('C:\Program Files (x86)\Intel\Driver and Support Assistant\DSATray.exe'); Args=@(); Match='Intel|Arc' },
        @{ Name='AMD Software'; Paths=@('C:\Program Files\AMD\CNext\CNext\RadeonSoftware.exe'); Args=@(); Match='AMD|Radeon|RX' },
        @{ Name='NVIDIA App'; Paths=@('C:\Program Files\NVIDIA Corporation\NVIDIA app\CEF\NVIDIA App.exe'); Args=@(); Match='NVIDIA|GeForce|Quadro|RTX|GTX' },
        @{ Name='GeForce Experience'; Paths=@('C:\Program Files\NVIDIA Corporation\NVIDIA GeForce Experience\NVIDIA GeForce Experience.exe'); Args=@(); Match='NVIDIA|GeForce|Quadro|RTX|GTX' },
        @{ Name='Logitech G HUB'; Paths=@('C:\Program Files\LGHUB\lghub.exe'); Args=@(); Match=$null },
        @{ Name='Razer Synapse'; Paths=@('C:\Program Files (x86)\Razer\Synapse3\WPFUI\Framework\Razer Synapse 3 Host.exe'); Args=@(); Match=$null },
        @{ Name='SteelSeries GG'; Paths=@('C:\Program Files\SteelSeries\GG\SteelSeriesGG.exe'); Args=@(); Match=$null }
    )

    $gpuNames = @()
    try {
        Write-Host '  Detecting GPU hardware...' -ForegroundColor Gray
        $gpuNames = @((Get-SystemInventoryCached).GPUs |
            Where-Object { $_.Name -notmatch 'Virtual|Remote|Basic Display|Microsoft Hyper-V|Miracast|Indirect' } |
            Select-Object -ExpandProperty Name)
    } catch {}

    Write-BlankLine
    $found = 0
    $launched = 0

    foreach ($candidate in $candidates) {
        if ($candidate.Match -and $gpuNames.Count -gt 0) {
            $matchGpu = $false
            foreach ($gpuName in $gpuNames) {
                if ($gpuName -match $candidate.Match) {
                    $matchGpu = $true
                    break
                }
            }
            if (-not $matchGpu) {
                Write-Host ('  ' + $candidate.Name + ' skipped (not relevant to detected hardware)') -ForegroundColor Gray
                continue
            }
        }

        $hit = $candidate.Paths | Where-Object { Test-Path $_ } | Select-Object -First 1
        if ($hit) {
            $found++
            try {
                Write-Host ('  Found ' + $candidate.Name + '. Launching...') -ForegroundColor Gray
                if ($candidate.Args.Count -gt 0) {
                    Start-Process -FilePath $hit -ArgumentList $candidate.Args -WindowStyle Minimized
                } else {
                    Start-Process -FilePath $hit -WindowStyle Minimized
                }
                Write-Ok ($candidate.Name + ' launched')
                $launched++
            } catch {
                Write-Err ($candidate.Name + ' launch failed: ' + $_)
            }
        } else {
            Write-Host ('  ' + $candidate.Name + ' not found (skipped)') -ForegroundColor Gray
        }
    }

    if ($found -eq 0) {
        Add-SectionResult -Name 'Vendor Utilities' -Status 'Skipped' -Details 'No matching vendor utilities found'
    } elseif ($launched -eq $found) {
        Add-SectionResult -Name 'Vendor Utilities' -Status 'Success' -Details ($launched.ToString() + '/' + $found + ' utilities launched')
    } elseif ($launched -gt 0) {
        Add-SectionResult -Name 'Vendor Utilities' -Status 'Partial' -Details ($launched.ToString() + '/' + $found + ' utilities launched')
    } else {
        Add-SectionResult -Name 'Vendor Utilities' -Status 'Failed' -Details 'Vendor utilities found but none launched successfully'
    }
}

function Get-NvidiaDisplayVersionFromWindowsVersion {
    param([string]$DriverVersion)

    if ([string]::IsNullOrWhiteSpace($DriverVersion)) { return $null }
    $digits = ($DriverVersion -replace '[^0-9]', '')
    if ($digits.Length -lt 5) { return $null }

    $last5 = $digits.Substring($digits.Length - 5)
    $major = $last5.Substring(0, $last5.Length - 2)
    $minor = $last5.Substring($last5.Length - 2)
    return ($major + '.' + $minor)
}

function Compare-VersionStrings {
    param(
        [string]$A,
        [string]$B
    )

    try {
        $va = [version](($A -replace '[^0-9\.]', ''))
        $vb = [version](($B -replace '[^0-9\.]', ''))
        return $va.CompareTo($vb)
    } catch {
        return $null
    }
}

function Get-LatestAsusBiosInfo {
    param([string]$BoardProduct)
    if ($SkipWebLookup) { return $null }

    # ASUS URLs usually follow a slug pattern based on the model name
    # Example: https://www.asus.com/motherboards-components/motherboards/all-series/PRIME-B760M-A-WIFI/helpdesk_bios/
    $slug = $BoardProduct -replace '\s+', '-'
    return [pscustomobject]@{
        SourceUrl     = "https://www.asus.com/search/results?searchType=support&searchKey=$($BoardProduct)&Tab=Drivers_And_Tools"
        DirectLink    = "https://www.asus.com/motherboards-components/motherboards/all-series/$slug/helpdesk_bios/"
        LatestVersion = $null # Parsing requires JS/Headless browser
        Note          = "ASUS support pages require manual check due to dynamic content."
    }
}

function Get-LatestMsiBiosInfo {
    param([string]$BoardProduct)
    if ($SkipWebLookup) { return $null }

    # MSI URLs often use the product name directly
    # Example: https://www.msi.com/Motherboard/MAG-B650-TOMAHAWK-WIFI/support#bios
    $slug = $BoardProduct -replace '\s+', '-'
    return [pscustomobject]@{
        SourceUrl     = "https://www.msi.com/search/$($BoardProduct)"
        DirectLink    = "https://www.msi.com/Motherboard/$slug/support#bios"
        LatestVersion = $null # Parsing requires JS/Headless browser
        Note          = "MSI support pages require manual check due to dynamic content."
    }
}

function Get-LatestASRockBiosInfo {
    param(
        [string]$BoardProduct,
        [string]$BoardManufacturer
    )

    if ($BoardManufacturer -notmatch 'ASRock') { return $null }
    if ($SkipWebLookup) { return $null }

    try {
        $officialUrl = 'https://pg.asrock.com/support/index.asp?cat=BIOS'
        $lookupUrls = @(
            $officialUrl,
            'https://pg-asrock-com.translate.goog/support/index.asp?cat=BIOS&_x_tr_sl=auto&_x_tr_tl=en&_x_tr_hl=en'
        )
        foreach ($lookupUrl in $lookupUrls) {
            try { $content = (Invoke-WebRequestWithRetry -Uri $lookupUrl -TimeoutSec 30).Content } catch { continue }
            if (-not $content) { continue }
            foreach ($row in [regex]::Matches($content, '<tr[\s\S]*?</tr>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
                if ($row.Value -notmatch [regex]::Escape($BoardProduct)) { continue }
                $plainText = [System.Net.WebUtility]::HtmlDecode(($row.Value -replace '<[^>]+>', ' ')) -replace '\s+', ' '
                $match = [regex]::Match($plainText, [regex]::Escape($BoardProduct) + '\s+([0-9]+\.[0-9A-Za-z\.]+)\s+([0-9]{1,4}[/-][0-9]{1,2}[/-][0-9]{1,4})', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
                if ($match.Success) {
                    return [pscustomobject]@{
                        SourceUrl     = $officialUrl
                        RetrievedVia  = $(if ($lookupUrl -eq $officialUrl) { 'Direct' } else { 'Google Translate proxy' })
                        Board         = $BoardProduct
                        LatestVersion = $match.Groups[1].Value.Trim()
                        LatestDate    = $match.Groups[2].Value.Trim()
                    }
                }
            }
        }

        return $null
    } catch {
        return $null
    }
}

function Get-NvidiaLatestDriverVersion {
    if ($SkipWebLookup) { return $null }

    # Quick connectivity check
    if (-not (Test-Connection -ComputerName www.nvidia.com -Count 1 -Quiet)) {
        return $null
    }

    try {
        $driversPage = Invoke-WebRequestWithRetry -Uri 'https://www.nvidia.com/en-us/drivers/' -TimeoutSec 20
        $content = $driversPage.Content
        if (-not $content) { return $null }

        $matches = [regex]::Matches($content, '\b(\d{3}\.\d{2})\b')
        if (-not $matches -or $matches.Count -eq 0) { return $null }

        $versions = $matches | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
        $latest = $versions | Sort-Object {
            try { [version]$_ } catch { [version]'0.0' }
        } | Select-Object -Last 1

        return [pscustomobject]@{
            LatestVersion = $latest
            SourceUrl     = 'https://www.nvidia.com/en-us/drivers/'
        }
    } catch {
        return $null
    }
}

function Get-AmdDriverInfo {
    return [pscustomobject]@{
        SourceUrl = 'https://www.amd.com/en/support/download/drivers.html'
        ToolUrl   = 'https://www.amd.com/en/resources/support-articles/faqs/GPU-131.html'
        Note      = 'AMD latest driver detection is best handled by AMD Auto-Detect and Install Tool.'
    }
}

function Get-IntelDriverInfo {
    return [pscustomobject]@{
        SourceUrl      = 'https://www.intel.com/content/www/us/en/support/detect.html'
        DownloadCenter = 'https://www.intel.com/content/www/us/en/download-center/home.html'
        Note           = 'Intel latest driver detection is best handled by Intel Driver and Support Assistant.'
    }
}

function Check-BIOS {
    if (-not (Should-RunPhase 'Hardware')) { return }

    Write-Section '[10/20] Checking motherboard BIOS version (read-only)...'

    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would compare the installed BIOS with official vendor information; no firmware action is ever taken.'
        Add-SectionResult -Name 'BIOS Check' -Status 'Audit' -Details 'Would perform a read-only BIOS version comparison'
        return
    }

    try {
        Write-Host '  Reading motherboard information...' -ForegroundColor Gray
        $sharedInventory = Get-SystemInventoryCached
        $computerSystem = $sharedInventory.ComputerSystem
        $bios = $sharedInventory.BIOS
        $baseBoard = $sharedInventory.BaseBoard

        Write-Host ('  Manufacturer: ' + $computerSystem.Manufacturer) -ForegroundColor Gray
        Write-Host ('  Model: ' + $computerSystem.Model) -ForegroundColor Gray
        Write-Host ('  Motherboard: ' + $baseBoard.Product) -ForegroundColor Gray
        Write-Host ('  BIOS Version: ' + $bios.SMBIOSBIOSVersion) -ForegroundColor Gray
        Write-Host ('  BIOS Date: ' + $bios.ReleaseDate) -ForegroundColor Gray

        if ($SkipWebLookup) {
            Write-Host '  Online BIOS lookup disabled by parameter' -ForegroundColor Gray
            Add-SectionResult -Name 'BIOS Check' -Status 'Skipped' -Details 'Web lookup disabled'
            return
        }

        $manufacturer = if ($baseBoard.Manufacturer -match 'ASUSTeK|ASUS') { 'ASUS' }
                       elseif ($baseBoard.Manufacturer -match 'Micro-Star|MSI') { 'MSI' }
                       elseif ($baseBoard.Manufacturer -match 'ASRock') { 'ASRock' }
                       elseif ($baseBoard.Manufacturer -match 'Gigabyte|GIGABYTE') { 'Gigabyte' }
                       else { $baseBoard.Manufacturer }
        $supportSlug = $baseBoard.Product -replace '\s+', '-'
        $vendorSupportUrl = switch -Regex ($manufacturer) {
            'ASUS'     { "https://www.asus.com/supportonly/$supportSlug/helpdesk_bios/"; break }
            'MSI'      { "https://www.msi.com/Motherboard/$supportSlug/support#bios"; break }
            'ASRock'   { 'https://pg.asrock.com/support/index.asp?cat=BIOS'; break }
            'Gigabyte' { "https://www.gigabyte.com/Search?kw=$([uri]::EscapeDataString($baseBoard.Product))"; break }
            'Dell'     { 'https://www.dell.com/support/home/drivers'; break }
            'HP'       { 'https://support.hp.com/drivers'; break }
            'Lenovo'   { 'https://pcsupport.lenovo.com/products'; break }
            default    { $null }
        }

        Write-Host '  Read-only check: this script will never download, launch, or install BIOS firmware.' -ForegroundColor Cyan
        $latestInfo = $null
        if ($manufacturer -eq 'ASRock') {
            Write-Host '  Checking the official ASRock BIOS listing...' -ForegroundColor Gray
            $latestInfo = Get-LatestASRockBiosInfo -BoardProduct $baseBoard.Product -BoardManufacturer $baseBoard.Manufacturer
        }

        if ($latestInfo -and $latestInfo.LatestVersion) {
            $installedVersion = [string]$bios.SMBIOSBIOSVersion
            $latestVersion = [string]$latestInfo.LatestVersion
            Write-Host "  Installed BIOS: $installedVersion" -ForegroundColor Gray
            Write-Host "  Latest official BIOS: $latestVersion ($($latestInfo.LatestDate))" -ForegroundColor Gray
            Write-Host "  Retrieved via: $($latestInfo.RetrievedVia); authority: ASRock" -ForegroundColor Gray
            $cmp = Compare-VersionStrings -A $installedVersion -B $latestVersion
            if ($cmp -lt 0) {
                Write-Warn "BIOS update available: installed $installedVersion, latest $latestVersion"
                Write-Host "  Official information: $($latestInfo.SourceUrl)" -ForegroundColor Yellow
                Add-SectionResult -Name 'BIOS Check' -Status 'Partial' -Details "Update available (informational only): installed $installedVersion, latest $latestVersion"
            } elseif ($cmp -eq 0) {
                Write-Ok "BIOS is current (version $installedVersion)"
                Add-SectionResult -Name 'BIOS Check' -Status 'Success' -Details "BIOS is current (version $installedVersion)"
            } else {
                Write-Ok "Installed BIOS $installedVersion is newer than the latest official listing found ($latestVersion)"
                Add-SectionResult -Name 'BIOS Check' -Status 'Success' -Details 'Installed BIOS is newer than official listing'
            }
        } else {
            Write-Warn 'Could not reliably determine the latest BIOS version automatically.'
            if ($vendorSupportUrl) { Write-Host "  Official vendor information: $vendorSupportUrl" -ForegroundColor Yellow }
            Add-SectionResult -Name 'BIOS Check' -Status 'ExpectedLimit' -Details 'Latest official BIOS version could not be determined; no action taken'
        }
    } catch {
        Write-Err ('Failed to get motherboard information: ' + $_)
        Add-SectionResult -Name 'BIOS Check' -Status 'Failed' -Details $_.ToString()
    }
}

function Check-SSDFirmware {
    if (-not (Should-RunPhase 'Hardware')) { return }

    Write-Section '[10a/20] Checking SSD firmware...'

    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would inspect installed SSDs and check for vendor firmware tools.'
        Add-SectionResult -Name 'SSD Firmware' -Status 'Audit' -Details 'Would inspect SSD firmware tools'
        return
    }

    try {
        $disks = @((Get-SystemInventoryCached).Disks | Where-Object { $_.MediaType -match 'SSD|Fixed' })
        if (-not $disks) {
            Write-Warn 'No internal SSDs detected'
            Add-SectionResult -Name 'SSD Firmware' -Status 'Skipped' -Details 'No internal SSDs detected'
            return
        }

        Write-Host ('  Found ' + $disks.Count + ' internal drive(s)') -ForegroundColor Gray
        $ssdVendors = @{}
        $storageHealthIssues = New-Object System.Collections.Generic.List[string]
        foreach ($disk in $disks) {
            $vendor = ($disk.Model -replace '\s+', ' ').Trim()
            if ($vendor -match '^([A-Za-z]+)') { $vendor = $Matches[1] }
            Write-Host ('  Drive: ' + $disk.Model + ' (' + $disk.MediaType + ', ' + [math]::Round($disk.Size/1GB) + ' GB, ' + $disk.InterfaceType + ')' ) -ForegroundColor Gray
        }

        Write-Host '  Reading storage reliability counters...' -ForegroundColor Gray
        try {
            foreach ($physicalDisk in @(Get-PhysicalDisk -ErrorAction Stop)) {
                $counter = $physicalDisk | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
                if (-not $counter) { continue }
                $summary = @()
                if ($null -ne $counter.Temperature) { $summary += "temperature $($counter.Temperature) C" }
                if ($null -ne $counter.Wear) { $summary += "wear $($counter.Wear)%" }
                if ($null -ne $counter.ReadErrorsTotal) { $summary += "read errors $($counter.ReadErrorsTotal)" }
                if ($null -ne $counter.WriteErrorsTotal) { $summary += "write errors $($counter.WriteErrorsTotal)" }
                Write-Host ("  Health: $($physicalDisk.FriendlyName) - " + $(if ($summary.Count) { $summary -join ', ' } else { 'no counters reported' })) -ForegroundColor Gray
                if (($counter.Temperature -as [int]) -ge 70) { $storageHealthIssues.Add("$($physicalDisk.FriendlyName) temperature is $($counter.Temperature) C") | Out-Null }
                if (($counter.ReadErrorsUncorrected -as [long]) -gt 0 -or ($counter.WriteErrorsUncorrected -as [long]) -gt 0) { $storageHealthIssues.Add("$($physicalDisk.FriendlyName) reports uncorrected errors") | Out-Null }
            }
        } catch {
            Write-Warn ('Storage reliability counters unavailable: ' + $_.Exception.Message)
        }

        $vendorTools = @{
            'Samsung' = @{ Name='Samsung Magician'; Paths=@('C:\Program Files\Samsung\Samsung Magician\SamsungMagician.exe','C:\Program Files (x86)\Samsung\Samsung Magician\SamsungMagician.exe'); Url='https://www.samsung.com/semiconductor/minisite/ssd/download/tools/' }
            'Western Digital' = @{ Name='WD Dashboard'; Paths=@('C:\Program Files\Western Digital\SSD Dashboard\WD SSD Dashboard.exe'); Url='https://www.westerndigital.com/support/product/downloads' }
            'Crucial' = @{ Name='Crucial Storage Executive'; Paths=@('C:\Program Files\Crucial\Crucial Storage Executive\StorageExecutive.exe'); Url='https://www.crucial.com/support/storage-executive' }
            'Kingston' = @{ Name='Kingston SSD Manager'; Paths=@('C:\Program Files\Kingston\SSD Manager\SSDManager.exe','C:\Program Files (x86)\Kingston\SSD Manager\SSDManager.exe'); Url='https://www.kingston.com/en/support/technical/ssd-manager' }
            'SK Hynix' = @{ Name='SK Hynix SSD ToolBox'; Paths=@('C:\Program Files\SK Hynix\SSD ToolBox\SSDToolBox.exe','C:\Program Files (x86)\SK Hynix\SSD ToolBox\SSDToolBox.exe'); Url='https://hynix.com/support/download' }
            'Intel' = @{ Name='Intel SSD Toolbox'; Paths=@('C:\Program Files\Intel\Intel(R) SSD Toolbox\IntelSSDToolbox.exe','C:\Program Files (x86)\Intel\Intel(R) SSD Toolbox\IntelSSDToolbox.exe'); Url='https://www.intel.com/content/www/us/en/support/detect.html' }
            'Solidigm' = @{ Name='Solidigm Storage Tool'; Paths=@('C:\Program Files\Solidigm\Solidigm Storage Tool\Solidigm.UI.exe'); Url='https://www.solidigm.com/support-page/drivers-downloads/ka-00085.html' }
            'SanDisk' = @{ Name='SanDisk Dashboard'; Paths=@('C:\Program Files\SanDisk\SSD Dashboard\SanDisk SSD Dashboard.exe'); Url='https://support-en.sandisk.com/app/products/downloads/softwaredownloads' }
            'Seagate' = @{ Name='SeaTools'; Paths=@('C:\Program Files\Seagate\SeaTools5\SeaTools.exe'); Url='https://www.seagate.com/support/downloads/seatools/' }
            'Corsair' = @{ Name='Corsair SSD Toolbox'; Paths=@('C:\Program Files (x86)\Corsair\Corsair SSD Toolbox\CSSDT.exe'); Url='https://www.corsair.com/downloads' }
            'TEAMGROUP|TEAM' = @{ Name='TEAMGROUP S.M.A.R.T. Tool'; Paths=@('C:\Program Files (x86)\SMART_Tool_TG\SMART_Tool_TG.exe','C:\Program Files\SMART_Tool_TG\SMART_Tool_TG.exe'); Url='https://www.teamgroupinc.com/en/support/download/' }
        }

        $foundTools = 0
        $launchedTools = 0
        $deferredTools = 0
        $missingLinks = @()

        foreach ($disk in $disks) {
            $model = $disk.Model
            $vendorKey = $null
            foreach ($key in $vendorTools.Keys) {
                $patterns = $key -split '\|'
                foreach ($pattern in $patterns) {
                    if ($model -match [regex]::Escape($pattern)) {
                        $vendorKey = $key
                        break
                    }
                }
                if ($vendorKey) { break }
            }

            if (-not $vendorKey) { continue }

            $tool = $vendorTools[$vendorKey]
            $hit = $tool.Paths | Where-Object { Test-Path $_ } | Select-Object -First 1
            
            if ($hit) {
                $foundTools++
                if (-not $script:Context.IsAdmin) {
                    Write-ExpectedWarn ($tool.Name + ' is installed, but its GUI requires elevation; launch deferred.')
                    $deferredTools++
                    continue
                }
                try {
                    Write-Host ('  Found ' + $tool.Name + '. Launching...') -ForegroundColor Gray
                    Start-Process -FilePath $hit -WindowStyle Minimized
                    Write-Ok ($tool.Name + ' launched')
                    $launchedTools++
                } catch {
                    Write-Err ($tool.Name + ' launch failed: ' + $_)
                }
            } else {
                Write-Host ('  ' + $tool.Name + ' not found. Download: ' + $tool.Url) -ForegroundColor Yellow
                $missingTools = [pscustomobject]@{ Vendor=$vendorKey; Name=$tool.Name; Url=$tool.Url }
                $missingLinks += $missingTools
            }
        }

        if ($missingLinks.Count -gt 0) {
            Write-BlankLine
            Write-Host '  Vendor firmware tools missing:' -ForegroundColor Cyan
            foreach ($link in $missingLinks) {
                Write-Host ('    - ' + $link.Name + ': ' + $link.Url) -ForegroundColor Yellow
            }
        }

        if ($storageHealthIssues.Count -gt 0) {
            foreach ($issue in $storageHealthIssues) { Write-Warn $issue }
            Add-SectionResult -Name 'SSD Firmware' -Status 'Partial' -Details ($storageHealthIssues -join '; ')
        } elseif ($foundTools -eq 0) {
            Add-SectionResult -Name 'SSD Firmware' -Status 'Skipped' -Details 'No vendor SSD firmware tools found'
        } elseif ($deferredTools -gt 0 -and $launchedTools -eq 0) {
            Add-SectionResult -Name 'SSD Firmware' -Status 'ExpectedLimit' -Details "$deferredTools vendor tool(s) found; elevation required to launch"
        } elseif ($launchedTools -eq $foundTools) {
            Add-SectionResult -Name 'SSD Firmware' -Status 'Success' -Details ($launchedTools.ToString() + '/' + $foundTools + ' vendor tools launched')
        } elseif ($launchedTools -gt 0) {
            Add-SectionResult -Name 'SSD Firmware' -Status 'Partial' -Details ($launchedTools.ToString() + '/' + $foundTools + ' vendor tools launched')
        } else {
            Add-SectionResult -Name 'SSD Firmware' -Status 'Failed' -Details 'Vendor SSD tools found but none launched'
        }
    } catch {
        Write-Err ('SSD firmware check failed: ' + $_)
        Add-SectionResult -Name 'SSD Firmware' -Status 'Failed' -Details $_.ToString()
    }
}

function Check-GPUDrivers {
    if (-not (Should-RunPhase 'Hardware')) { return }

    Write-Section '[11/20] Checking graphics driver versions online...'

    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would inspect local GPU and compare to online data if supported.'
        Add-SectionResult -Name 'GPU Driver Check' -Status 'Audit' -Details 'Would inspect GPU and perform driver lookup'
        return
    }

    try {
        Write-Host '  Detecting graphics hardware...' -ForegroundColor Gray
        $gpus = (Get-SystemInventoryCached).GPUs
        $physicalGpu = $null

        foreach ($gpu in $gpus) {
            if ($gpu.Name -notmatch 'Virtual|Remote|Basic Display|Microsoft Hyper-V|Miracast|Indirect') {
                $physicalGpu = $gpu
                break
            }
        }

        if (-not $physicalGpu) {
            Write-Warn 'No physical GPU detected'
            Add-SectionResult -Name 'GPU Driver Check' -Status 'Skipped' -Details 'No physical GPU detected'
            return
        }

        Write-Host ('  Graphics Card: ' + $physicalGpu.Name) -ForegroundColor Gray
        Write-Host ('  Driver Version (Windows): ' + $physicalGpu.DriverVersion) -ForegroundColor Gray
        Write-Host ('  Driver Date: ' + $physicalGpu.DriverDate) -ForegroundColor Gray

        if ($physicalGpu.Name -match 'NVIDIA|GeForce|Quadro|RTX|GTX') {
            $installedNvidiaVersion = Get-NvidiaDisplayVersionFromWindowsVersion -DriverVersion $physicalGpu.DriverVersion
            if ($installedNvidiaVersion) {
                Write-Host ('  Interpreted NVIDIA driver version: ' + $installedNvidiaVersion) -ForegroundColor Gray
            }

            if ($SkipWebLookup) {
                Write-Host '  Online NVIDIA lookup disabled by parameter' -ForegroundColor Gray
                Add-SectionResult -Name 'GPU Driver Check' -Status 'Skipped' -Details 'Web lookup disabled'
                return
            }

            $nvidiaLatest = Get-NvidiaLatestDriverVersion
            if ($nvidiaLatest -and $nvidiaLatest.LatestVersion) {
                Write-Host ('  Latest NVIDIA version found online: ' + $nvidiaLatest.LatestVersion) -ForegroundColor Gray
                Write-Host ('  Source: ' + $nvidiaLatest.SourceUrl) -ForegroundColor Gray
                if ($installedNvidiaVersion) {
                    $cmp = Compare-VersionStrings -A $installedNvidiaVersion -B $nvidiaLatest.LatestVersion
                    if ($cmp -lt 0) {
                        Write-Warn ('NVIDIA driver update available: installed ' + $installedNvidiaVersion + ', latest ' + $nvidiaLatest.LatestVersion)
                        Add-SectionResult -Name 'GPU Driver Check' -Status 'Partial' -Details 'NVIDIA driver update appears available'
                    } elseif ($cmp -eq 0) {
                        Write-Ok 'NVIDIA driver appears up to date'
                        Add-SectionResult -Name 'GPU Driver Check' -Status 'Success' -Details 'NVIDIA driver appears current'
                    } else {
                        Write-Ok 'Installed NVIDIA driver appears newer than parsed website version'
                        Add-SectionResult -Name 'GPU Driver Check' -Status 'Success' -Details 'Installed NVIDIA driver appears newer than parsed website value'
                    }
                } else {
                    Add-SectionResult -Name 'GPU Driver Check' -Status 'Success' -Details 'NVIDIA latest version found; local driver mapping unavailable'
                }
            } else {
                Write-ExpectedWarn 'Automatic NVIDIA latest-driver lookup failed. This is often expected because NVIDIA pages can be dynamic or bot-protected.'
                Write-Host '  Use NVIDIA App or GeForce Experience for authoritative driver checks.' -ForegroundColor Gray
                Add-SectionResult -Name 'GPU Driver Check' -Status 'ExpectedLimit' -Details 'NVIDIA site unavailable or unparseable'
            }
        } elseif ($physicalGpu.Name -match 'AMD|Radeon|RX') {
            $amdInfo = Get-AmdDriverInfo
            Write-Warn $amdInfo.Note
            Write-Host ('  AMD Drivers and Support: ' + $amdInfo.SourceUrl) -ForegroundColor Gray
            Write-Host ('  AMD Auto-Detect Tool: ' + $amdInfo.ToolUrl) -ForegroundColor Gray
            Add-SectionResult -Name 'GPU Driver Check' -Status 'ExpectedLimit' -Details 'AMD automatic latest version lookup delegated to vendor tool'
        } elseif ($physicalGpu.Name -match 'Intel|Intel\(R\)|Arc') {
            $intelInfo = Get-IntelDriverInfo
            Write-Warn $intelInfo.Note
            Write-Host ('  Intel Driver and Support Assistant: ' + $intelInfo.SourceUrl) -ForegroundColor Gray
            Write-Host ('  Intel Download Center: ' + $intelInfo.DownloadCenter) -ForegroundColor Gray
            Add-SectionResult -Name 'GPU Driver Check' -Status 'ExpectedLimit' -Details 'Intel automatic latest version lookup delegated to vendor tool'
        } else {
            Write-Warn 'GPU manufacturer not automatically detected.'
            Add-SectionResult -Name 'GPU Driver Check' -Status 'ExpectedLimit' -Details 'GPU vendor could not be classified'
        }
    } catch {
        Write-Err ('Failed to get graphics card information: ' + $_)
        Add-SectionResult -Name 'GPU Driver Check' -Status 'Failed' -Details $_.ToString()
    }
}

function Check-MonitorDrivers {
    if (-not (Should-RunPhase 'Hardware')) { return }

    Write-Section '[11a/20] Checking monitor drivers...'

    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would inspect connected monitors and report their signed Windows drivers.'
        Add-SectionResult -Name 'Monitor Driver Check' -Status 'Audit' -Details 'Would inspect monitor hardware IDs and signed drivers'
        return
    }

    try {
        $monitors = @(Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop |
            Where-Object { $_.PNPClass -eq 'Monitor' -and $_.DeviceID })

        if ($monitors.Count -eq 0) {
            Write-Warn 'No connected Plug and Play monitors were detected'
            Add-SectionResult -Name 'Monitor Driver Check' -Status 'Skipped' -Details 'No connected PnP monitors detected'
            return
        }

        $signedDrivers = @(Get-CimInstance -ClassName Win32_PnPSignedDriver -ErrorAction SilentlyContinue)
        $decoGearFound = $false

        foreach ($monitor in $monitors) {
            $driver = $signedDrivers | Where-Object { $_.DeviceID -eq $monitor.DeviceID } | Select-Object -First 1
            $hardwareId = (($monitor.DeviceID -split '\\') | Select-Object -First 2) -join '\'
            $isDecoEvolution495K = $monitor.DeviceID -match '^DISPLAY\\VLK4900\\'
            if ($isDecoEvolution495K) { $decoGearFound = $true }

            $displayName = if ($isDecoEvolution495K) { 'Deco Gear DGEVOLUTION495K' } else { $monitor.Name }
            Write-Host ('  Monitor: ' + $displayName) -ForegroundColor Gray
            Write-Host ('  Hardware ID: ' + $hardwareId) -ForegroundColor Gray
            if ($driver) {
                Write-Host ('  Driver: ' + $driver.DriverProviderName + ' ' + $driver.DriverVersion + ' (' + $driver.InfName + ')') -ForegroundColor Gray
            } else {
                Write-Warn ('No signed driver record found for ' + $displayName)
            }

            if ($isDecoEvolution495K) {
                Write-Ok 'Deco Gear monitor detected and included in the Windows Update driver pass'
                Write-Host '  Deco Gear publishes a manual for this model but no separate driver or firmware download.' -ForegroundColor Gray
                Write-Host '  Official support: https://decobrands.onsitesupport.io/knowledge-base/article/dgevolution495k' -ForegroundColor Yellow
            }
        }

        if ($decoGearFound) {
            Add-SectionResult -Name 'Monitor Driver Check' -Status 'Success' -Details 'Deco Gear DGEVOLUTION495K detected; signed Windows driver inspected and covered by Windows Update'
        } else {
            Add-SectionResult -Name 'Monitor Driver Check' -Status 'Success' -Details ($monitors.Count.ToString() + ' connected monitor driver(s) inspected')
        }
    } catch {
        Write-Err ('Monitor driver check failed: ' + $_)
        Add-SectionResult -Name 'Monitor Driver Check' -Status 'Failed' -Details $_.ToString()
    }
}

function Update-MicrosoftStoreApps {
    if (-not (Should-RunPhase 'Core')) { return }

    Write-Section '[12/20] Checking Microsoft Store source and app coverage...'

    if ($AuditOnly) {
        Write-Info 'AuditOnly enabled. Would list winget sources.'
        Add-SectionResult -Name 'Microsoft Store Coverage' -Status 'Audit' -Details 'Would list winget sources'
        return
    }

    $commandPresent = $false
    if ($script:Capabilities.ContainsKey('winget') -and $script:Capabilities['winget']) {
        $commandPresent = $true
        try {
            Write-Host '  Listing winget sources...' -ForegroundColor Gray
            $sourceResult = Invoke-TimedExternalCommand -FilePath 'winget' -Arguments @('source','list')
            if (-not $sourceResult.Success) { throw ('winget source list failed: ' + $sourceResult.Error) }
            Write-Ok 'winget source list completed'
            Add-SectionResult -Name 'Microsoft Store Coverage' -Status 'Success' -Details 'winget source list completed'
        } catch {
            Write-Err ('winget source list failed: ' + $_)
            Add-SectionResult -Name 'Microsoft Store Coverage' -Status 'Failed' -Details $_.ToString()
        }
    } else {
        Write-Host '  winget not found (skipped)' -ForegroundColor Gray
    }

    if (-not $commandPresent) {
        Add-SectionResult -Name 'Microsoft Store Coverage' -Status 'Skipped' -Details 'winget not installed'
    }
}

function Report-SystemState {
    if (-not (Should-RunPhase 'Core')) { return }

    Write-Section '[18/20] Reporting current system state...'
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

    Write-Section '[13/20] Updating WSL components...'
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

    Write-Section '[14/20] Updating Windows Defender signatures...'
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

    Write-Section '[17/20] Updating Ollama models...'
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

    Write-Section '[15/20] Updating apt packages (WSL)...'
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

    Write-Section '[16/20] Updating PowerShell help...'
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

    Write-Section '[16a/20] Updating PowerShell platform and resources...'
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

    Write-Section '[16b/20] Checking Docker Desktop...'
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
        $executable = if ($script:CommandPaths.ContainsKey($provider.File)) { $script:CommandPaths[$provider.File] } else { $provider.File }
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
        if ($check.Name -ne 'Windows Update' -and -not ($script:Capabilities.ContainsKey($check.File) -and $script:Capabilities[$check.File])) { continue }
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

function Save-ResumeState {
    param([string]$LastCompletedStep)
    if ($AuditOnly) { return }
    if (-not (Test-Path $script:StateRoot)) { New-Item -ItemType Directory -Path $script:StateRoot -Force | Out-Null }
    if ($LastCompletedStep -and $script:CompletedSteps -notcontains $LastCompletedStep) { $script:CompletedSteps.Add($LastCompletedStep) | Out-Null }
    [pscustomobject]@{
        ScriptVersion=$script:ScriptVersion
        Updated=(Get-Date).ToString('o')
        Mode=$Mode
        Categories=$script:SelectedCategories
        CompletedSteps=@($script:CompletedSteps)
    } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:ResumeFile -Encoding UTF8
}

function Import-ResumeState {
    if (-not $Resume -or -not (Test-Path $script:ResumeFile)) { return }
    try {
        $state = Get-Content -LiteralPath $script:ResumeFile -Raw | ConvertFrom-Json
        foreach ($step in @($state.CompletedSteps)) { $script:CompletedSteps.Add([string]$step) | Out-Null }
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
    & $Action
    Write-Info ("Saving resume checkpoint after '$Name'...")
    Save-ResumeState -LastCompletedStep $Name
    Write-Ok ("Step '$Name' finished")
}

function Initialize-HardwareWebCache {
    if ($SkipWebLookup -or $AuditOnly -or -not (Should-RunPhase 'Hardware')) { return }
    $inventory = Get-SystemInventoryCached
    $urls = New-Object System.Collections.Generic.List[string]
    $urls.Add('https://www.nvidia.com/en-us/drivers/') | Out-Null
    if ($inventory.BaseBoard.Manufacturer -match 'ASRock') {
        $urls.Add('https://pg.asrock.com/support/index.asp?cat=BIOS') | Out-Null
        $urls.Add('https://pg-asrock-com.translate.goog/support/index.asp?cat=BIOS&_x_tr_sl=auto&_x_tr_tl=en&_x_tr_hl=en') | Out-Null
    }

    Write-Host '  Fetching independent hardware data sources concurrently...' -ForegroundColor Gray
    $jobs = @()
    foreach ($uri in @($urls | Select-Object -Unique)) {
        $jobs += Start-Job -ScriptBlock {
            param($RequestUri,$Retries)
            for ($attempt=1; $attempt -le $Retries; $attempt++) {
                try {
                    $response = Invoke-WebRequest -Uri $RequestUri -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
                    return [pscustomobject]@{ Uri=$RequestUri; Success=$true; Content=$response.Content }
                } catch {
                    if ($attempt -lt $Retries) { Start-Sleep -Seconds ([math]::Min(30,[math]::Pow(2,$attempt-1))) }
                    else { return [pscustomobject]@{ Uri=$RequestUri; Success=$false; Content=$null } }
                }
            }
        } -ArgumentList $uri,$NetworkRetryCount
    }
    $null = Wait-Job -Job $jobs -Timeout ([math]::Min($CommandTimeoutSeconds,120))
    foreach ($job in $jobs) {
        $item = Receive-Job -Job $job -ErrorAction SilentlyContinue
        if ($item -and $item.Success) { $script:WebResponseCache[$item.Uri] = [pscustomobject]@{ Content=$item.Content } }
        Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
    }
}

function Finish-Up {
    Write-Section '[19/20] Final summary...'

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

    try {
        Stop-Transcript | Out-Null
    } catch {}

    $failedCount = @($script:SectionResults | Where-Object { $_.Status -eq 'Failed' }).Count
    $script:ExitCode = if ($failedCount -gt 0) { 1 } else { 0 }
    if (-not $AuditOnly -and $script:ExitCode -eq 0 -and -not $script:Context.PendingRebootAtEnd) {
        Remove-Item -LiteralPath $script:ResumeFile -Force -ErrorAction SilentlyContinue
    } elseif (-not $AuditOnly -and $script:Context.PendingRebootAtEnd) {
        Write-Info "A reboot is pending. Re-run with -Resume to continue from the saved checkpoint."
    }
}

function Show-UsageHints {
    Write-Section '[20/20] Usage hints...'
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
    Invoke-UpdateStep -Name 'Inventory Snapshots' -Phase Snapshots -Action { Export-InventorySnapshots }
    if (-not $AuditOnly -and ((Should-RunPhase 'Packages') -or (Should-RunPhase 'Tools'))) {
        $null = Get-PackageVersionSnapshot -Stage Initial -Step 'Full run'
    }
    Invoke-UpdateStep -Name 'WinGet Packages' -Phase Packages -Action { Update-WingetPackages }
    Invoke-UpdateStep -Name 'Python Packages' -Phase Packages -Action { Update-PythonPackages }
    Invoke-UpdateStep -Name 'Windows Update' -Phase Windows -Action { Update-WindowsAndDrivers }
    Invoke-UpdateStep -Name 'Common Package Managers' -Phase Packages -Action { Update-CommonPackageManagers }
    Invoke-UpdateStep -Name '.NET and Rust Tooling' -Phase Tools -Action { Update-DotNetAndRust }
    Invoke-UpdateStep -Name 'Additional Python Tools' -Phase Tools -Action { Update-AdditionalPythonTools }
    Invoke-UpdateStep -Name 'Microsoft Store Coverage' -Phase Core -Action { Update-MicrosoftStoreApps }
    Invoke-UpdateStep -Name 'WSL Components' -Phase Packages -Action { Update-WSLDistros }
    Invoke-UpdateStep -Name 'Defender Signatures' -Phase Core -Action { Update-DefenderSignatures }
    Invoke-UpdateStep -Name 'Apt Packages' -Phase Packages -Action { Update-Apt }
    Invoke-UpdateStep -Name 'PowerShell Help' -Phase Tools -Action { Update-PowerShellHelp }
    Invoke-UpdateStep -Name 'PowerShell Platform' -Phase Tools -Action { Update-PowerShellPlatform }
    Invoke-UpdateStep -Name 'Docker Desktop' -Phase Tools -Action { Update-DockerDesktop }
    Invoke-UpdateStep -Name 'Ollama Models' -Phase Tools -Action { Update-OllamaModels }
    Invoke-UpdateStep -Name 'System State' -Phase Core -Action { Report-SystemState }

    # Hardware checks intentionally run last and are enabled by default.
    Initialize-HardwareWebCache
    Invoke-UpdateStep -Name 'Steam' -Phase Hardware -Action { Update-Steam }
    Invoke-UpdateStep -Name 'Vendor Utilities' -Phase Hardware -Action { Update-VendorUtilities }
    Invoke-UpdateStep -Name 'BIOS Check' -Phase Hardware -Action { Check-BIOS }
    Invoke-UpdateStep -Name 'SSD Firmware' -Phase Hardware -Action { Check-SSDFirmware }
    Invoke-UpdateStep -Name 'GPU Driver Check' -Phase Hardware -Action { Check-GPUDrivers }
    Invoke-UpdateStep -Name 'Monitor Driver Check' -Phase Hardware -Action { Check-MonitorDrivers }
    if (-not $AuditOnly -and ((Should-RunPhase 'Packages') -or (Should-RunPhase 'Tools'))) {
        $null = Get-PackageVersionSnapshot -Stage Final -Step 'Full run'
    }
}
Finish-Up
Show-UsageHints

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
