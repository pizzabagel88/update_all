# Function library: dot-sourced by UpdateAll.ps1 to share run context. Importing does not run updates.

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
    $prefix = if ($script:ActiveStepNumber -and $script:StepTotal) { "[$script:ActiveStepNumber/$script:StepTotal] " } else { '' }
    Write-Host "[$timestamp] $prefix$Text" -ForegroundColor Yellow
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
    if ($Value.Length -eq 0) { return '""' }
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
    if ($extension -in @('.cmd','.bat')) {
        # cmd.exe uses its own outer quote pair, not C-runtime backslash escapes.
        $psi.Arguments = '/d /s /c "' + $actualArgs[3] + '"'
    }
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
        [int]$TimeoutSeconds = $CommandTimeoutSeconds,
        [switch]$RetryOnlyTransient,
        [string]$Activity = ''
    )
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $result = Invoke-TimedExternalCommand -FilePath $FilePath -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds -Activity $Activity
        $result | Add-Member -NotePropertyName Attempts -NotePropertyValue $attempt -Force
        if ($result.Success -or $attempt -eq $MaxAttempts) { return $result }
        if ($RetryOnlyTransient -and ($result.Output + $result.Error) -notmatch 'ConnectionError|ConnectionReset|ConnectionAborted|ReadTimeout|ConnectTimeout|Temporary failure|connection (?:reset|timed out)|429|503') { return $result }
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
        [switch]$AllowNonZero,
        [switch]$RetryOnlyTransient
    )

    try {
        $commandResult = Invoke-CommandWithRetry -FilePath $FilePath -Arguments $Arguments -MaxAttempts $NetworkRetryCount -RetryOnlyTransient:$RetryOnlyTransient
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
