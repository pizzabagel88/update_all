function Get-CommandFailureDetail {
    param($Result)
    $detail = ($Result.Output + "`n" + $Result.Error).Trim()
    if ($detail) { return $detail }
    return "exit $($Result.ExitCode)"
}

function Get-PipDependencyIssues {
    param($Result)
    if ($Result.Success) { return }
    $lines = @($Result.Output -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($Result.ExitCode -ne 1 -or $lines.Count -eq 0 -or @($lines | Where-Object { $_ -notmatch '^\S+ \S+ (?:has requirement .+, but you have .+|requires .+, which is not installed\.)$' }).Count -gt 0) {
        throw ('Cannot validate Python dependencies: ' + (Get-CommandFailureDetail $Result))
    }
    $lines | Sort-Object -Unique
}

function Update-PythonPackages {
    if (-not (Should-RunPhase 'Packages')) { return }
    Write-Section 'Updating pip and Python packages...'
    if ($AuditOnly) {
        Write-Info ("AuditOnly enabled. Python target: $script:PythonTarget. Would check dependencies and update packages.")
        Add-SectionResult -Name 'Python Packages' -Status Audit -Details 'Would check dependencies and update selected Python environment'
        return
    }
    if (-not $script:PythonTarget) {
        Add-SectionResult -Name 'Python Packages' -Status Skipped -Details 'python not installed'
        return
    }
    $python = $script:PythonTarget
    $issues = New-Object 'System.Collections.Generic.List[string]'
    $blockedDetails = New-Object 'System.Collections.Generic.List[string]'
    $updated = 0
    $blocked = 0
    $pipReady = $false
    Write-Info "Using Python interpreter: $python"
    try {
        $check = Invoke-TimedExternalCommand -FilePath $python -Arguments @('-m','pip','check') -TimeoutSeconds ([math]::Min(120,$CommandTimeoutSeconds)) -Activity 'initial pip dependency check'
        $baseline = @(Get-PipDependencyIssues $check)
        $pipReady = $true
        if ($baseline.Count) {
            Write-Warn ('Pre-existing Python dependency issues: ' + ($baseline -join '; '))
            Write-Info 'Updates will be retained only when they introduce no additional dependency issues.'
        }
        $pip = Invoke-CommandWithRetry -FilePath $python -Arguments @('-m','pip','install','--upgrade','--no-deps','pip') -MaxAttempts $NetworkRetryCount -RetryOnlyTransient -Activity 'pip update'
        if (-not $pip.Success) { $issues.Add('pip update: ' + (Get-CommandFailureDetail $pip)) }
        $list = Invoke-CommandWithRetry -FilePath $python -Arguments @('-m','pip','list','--outdated','--format=json') -MaxAttempts $NetworkRetryCount -RetryOnlyTransient -Activity 'outdated Python packages'
        if (-not $list.Success) { throw ('Package enumeration failed: ' + (Get-CommandFailureDetail $list)) }
        $parsed = $list.Output | ConvertFrom-Json -ErrorAction Stop
        $packages = @($parsed)
        foreach ($package in $packages) {
            if (-not $package.name -or -not $package.version) { throw 'pip returned an incomplete package entry.' }
            $name = [string]$package.name
            # Keep dependencies unchanged so restoring this package also restores
            # the environment. Candidates requiring coordinated upgrades are deferred.
            $install = Invoke-CommandWithRetry -FilePath $python -Arguments @('-m','pip','install','--upgrade','--no-deps',$name) -MaxAttempts $NetworkRetryCount -RetryOnlyTransient -Activity "update $name"
            $check = Invoke-TimedExternalCommand -FilePath $python -Arguments @('-m','pip','check') -TimeoutSeconds ([math]::Min(120,$CommandTimeoutSeconds)) -Activity "dependency validation after $name"
            $validationError = $null
            try { $after = @(Get-PipDependencyIssues $check) } catch { $validationError = $_.Exception.Message; $after = @() }
            $newIssues = @($after | Where-Object { $baseline -notcontains $_ })
            if ($install.Success -and -not $validationError -and $newIssues.Count -eq 0) {
                $updated++
                $baseline = $after
                Write-Ok "$name updated without new dependency conflicts"
                continue
            }
            $reason = if (-not $install.Success) { Get-CommandFailureDetail $install } elseif ($validationError) { $validationError } else { $newIssues -join '; ' }
            Write-Warn ("${name}: $reason")
            $blocked++
            if (-not $install.Success -or $validationError) { $issues.Add("${name}: $reason") }
            else { $blockedDetails.Add("${name}: $reason") }
            Write-Info ("Restoring $name==$($package.version) without changing dependencies.")
            $rollback = Invoke-TimedExternalCommand -FilePath $python -Arguments @('-m','pip','install','--force-reinstall','--no-deps',("$name==$($package.version)")) -Activity "rollback $name"
            if (-not $rollback.Success) { throw ("Rollback failed for ${name}: " + (Get-CommandFailureDetail $rollback)) }
            $restored = Invoke-TimedExternalCommand -FilePath $python -Arguments @('-m','pip','check') -TimeoutSeconds ([math]::Min(120,$CommandTimeoutSeconds)) -Activity "validate rollback of $name"
            $restoredIssues = @(Get-PipDependencyIssues $restored)
            if (@($restoredIssues | Where-Object { $baseline -notcontains $_ }).Count) { throw "Rollback of $name left new dependency conflicts; remaining Python updates stopped." }
            $baseline = $restoredIssues
        }
    } catch {
        $issues.Add($_.Exception.Message)
        Write-Err $_.Exception.Message
    }
    if ($pipReady) {
        $final = Invoke-TimedExternalCommand -FilePath $python -Arguments @('-m','pip','check') -TimeoutSeconds ([math]::Min(120,$CommandTimeoutSeconds)) -Activity 'final pip dependency check'
        if (-not $final.Success) { $issues.Add('Remaining dependency issues: ' + (Get-CommandFailureDetail $final)) }
    }
    foreach ($remnant in @(Get-PythonDistributionRemnants)) {
        $issues.Add("Invalid distribution remnant: $($remnant.FullName)")
    }
    if ($script:Capabilities['pipx']) {
        $pipx = Invoke-TimedExternalCommand -FilePath pipx -Arguments @('upgrade-all') -Activity 'pipx applications'
        if (-not $pipx.Success) { $issues.Add('pipx update: ' + (Get-CommandFailureDetail $pipx)) }
    }
    $status = if ($issues.Count -gt 0) { $(if ($pipReady) { 'Partial' } else { 'Failed' }) } elseif ($blockedDetails.Count -gt 0) { 'ExpectedLimit' } else { 'Success' }
    $detail = "Packages updated: $updated; blocked/failed: $blocked"
    if ($blockedDetails.Count) { $detail += '; Incompatible upgrades deferred: ' + ($blockedDetails -join '; ') }
    if ($issues.Count) { $detail += '; ' + ($issues -join '; '); Write-Warn $detail }
    Add-SectionResult -Name 'Python Packages' -Status $status -Details $detail
}
