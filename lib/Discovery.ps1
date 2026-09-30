function Get-WingetUpgradeDiscovery {
    # The official PowerShell API returns identities without table truncation.
    $hostPath = if ($script:Capabilities['pwsh']) { $script:CommandPaths['pwsh'] } else { (Get-Command powershell.exe).Source }
    $probe = Invoke-TimedExternalCommand -FilePath $hostPath -Arguments @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',(Join-Path $PSScriptRoot 'Get-WingetUpgrades.ps1')) -TimeoutSeconds ([math]::Min(120,$CommandTimeoutSeconds)) -Activity 'WinGet structured discovery'
    if ($probe.Success) {
        try {
            $packages = @(ConvertFrom-WingetUpgradeOutput -Output $probe.Output -Format Json)
            return [pscustomobject]@{ Success=$true; Packages=$packages; ExitCode=0; Error='' }
        } catch { Write-Warn $_.Exception.Message }
    }
    Write-Info 'WinGet structured discovery is unavailable; using the CLI table fallback.'
    $result = Invoke-TimedExternalCommand -FilePath 'winget' -Arguments @('list','--upgrade-available','--accept-source-agreements','--disable-interactivity') -TimeoutSeconds ([math]::Min(120,$CommandTimeoutSeconds)) -Activity 'WinGet CLI discovery'
    # APPINSTALLER_CLI_ERROR_UPDATE_NOT_APPLICABLE: no applicable updates.
    if ($result.ExitCode -eq -1978335189) {
        return [pscustomobject]@{ Success=$true; Packages=@(); ExitCode=0; Error='' }
    }
    if ($result.Success) {
        try {
            $packages = @(ConvertFrom-WingetUpgradeOutput -Output $result.Output -Format Table)
            return [pscustomobject]@{ Success=$true; Packages=$packages; ExitCode=0; Error='' }
        } catch { $result.Error = $_.Exception.Message }
    }
    return [pscustomobject]@{ Success=$false; Packages=@(); ExitCode=$result.ExitCode; Error=$(if ($result.Error) { $result.Error } else { $result.Output }) }
}

function Get-PythonDistributionRemnants {
    foreach ($sitePath in @($script:PythonEnvironment.sites | Select-Object -Unique)) {
        if ($sitePath -and (Test-Path -LiteralPath $sitePath -PathType Container)) {
            Get-ChildItem -LiteralPath $sitePath -Filter '~*' -Force -ErrorAction SilentlyContinue
        }
    }
}

function Initialize-PythonTarget {
    $candidate = Resolve-UpdatePythonInterpreter -RequestedExecutable $PythonExecutable -ActiveEnvironment $(if ($env:VIRTUAL_ENV) { $env:VIRTUAL_ENV } else { $env:CONDA_PREFIX })
    if ($candidate) {
        # Query the executable itself, including launchers, and pin its real path.
        $probeCode = 'import json,sys,site; print(json.dumps(dict(executable=sys.executable,version=sys.version.split()[0],prefix=sys.prefix,base_prefix=sys.base_prefix,sites=site.getsitepackages()+([site.getusersitepackages()] if site.ENABLE_USER_SITE else []))))'
        $probe = Invoke-TimedExternalCommand -FilePath $candidate -Arguments @('-B','-c',$probeCode) -TimeoutSeconds 30 -Activity 'Python target inspection'
        if (-not $probe.Success) { throw "Cannot inspect Python target '$candidate': $($probe.Error)" }
        $script:PythonEnvironment = $probe.Output | ConvertFrom-Json -ErrorAction Stop
        if (-not $script:PythonEnvironment.executable -or -not (Test-Path -LiteralPath $script:PythonEnvironment.executable -PathType Leaf)) { throw 'Python probe did not return an executable.' }
        $script:PythonTarget = $script:PythonEnvironment.executable
        Write-Info ("Python {0}; environment: {1}" -f $script:PythonEnvironment.version,$script:PythonEnvironment.prefix)
    }
    if ($script:PythonTarget) { Write-Info ("Python update target: $script:PythonTarget") }
}
