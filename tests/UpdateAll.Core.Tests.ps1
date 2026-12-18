BeforeAll {
    $repo = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repo 'UpdateAll.Core.psm1') -Force
    . (Join-Path $repo 'lib/Runtime.ps1')
    . (Join-Path $repo 'lib/State.ps1')
    . (Join-Path $repo 'lib/Discovery.ps1')
    . (Join-Path $repo 'lib/Packages.ps1')
    . (Join-Path $repo 'lib/PythonUpdates.ps1')
    . (Join-Path $repo 'lib/Plan.ps1')
    $hostExe = (Get-Process -Id $PID).Path
}

Describe 'WinGet discovery parsing' {
    It 'retains full ID and source from a single structured result' {
        $rows = @(ConvertFrom-WingetUpgradeOutput -Format Json -Output '{"Packages":[{"Name":"Code","Id":"Microsoft.VisualStudioCode","Source":"winget"}]}')
        $rows.Count | Should -Be 1
        $rows[0].Id | Should -Be 'Microsoft.VisualStudioCode'
        $rows[0].Source | Should -Be 'winget'
    }
    It 'accepts an empty structured result' {
        @(ConvertFrom-WingetUpgradeOutput -Format Json -Output '{"Packages":[]}').Count | Should -Be 0
    }
    It 'rejects missing identities or unexpected schemas' -TestCases @(
        @{ Data='{"Packages":[{"Name":"Code"}]}' }, @{ Data='{}' }, @{ Data='not json' }
    ) { param($Data)
        { ConvertFrom-WingetUpgradeOutput -Format Json -Output $Data } | Should -Throw
    }
    It 'finds a localized table after progress output and preserves Store IDs' {
        $table = "Checking sources...`nNom Identifiant Version Disponible Source`n---------------------------------------------------`nExample Store App XP89DCGQ3K6VLD 1.0 2.0 msstore`n1 mises a jour disponibles."
        $rows = @(ConvertFrom-WingetUpgradeOutput -Output $table)
        $rows.Count | Should -Be 1
        $rows[0].Id | Should -Be 'XP89DCGQ3K6VLD'
        $rows[0].Name | Should -Be 'Example Store App'
    }
    It 'rejects truncated IDs and malformed rows' -TestCases @(
        @{ Row='Code Microsoft.VS... 1 2 winget' }, @{ Row='bad row' }
    ) { param($Row)
        { ConvertFrom-WingetUpgradeOutput -Output "Name Id Version Available Source`n----------------------------------`n$Row" } | Should -Throw
    }
    It 'does not treat arbitrary error text as an empty upgrade list' {
        { ConvertFrom-WingetUpgradeOutput -Output 'Source lookup failed' } | Should -Throw
    }
    It 'does not confuse a numeric package name with the summary line' {
        $rows = @(ConvertFrom-WingetUpgradeOutput -Output "Name Id Version Available Source`n-------------------------------------`n7 Zip 7zip.7zip 1 2 winget`n1 upgrades available.")
        $rows.Count | Should -Be 1
        $rows[0].Id | Should -Be '7zip.7zip'
    }
    It 'accepts package IDs containing plus signs' {
        $rows = @(ConvertFrom-WingetUpgradeOutput -Output "Name Id Version Available Source`n-------------------------------------`nNotepad++ (64-bit x64) Notepad++.Notepad++ 8.7 8.8 winget")
        $rows.Count | Should -Be 1
        $rows[0].Id | Should -Be 'Notepad++.Notepad++'
    }
}

Describe 'Python target selection' {
    BeforeEach {
        $environment = Join-Path $TestDrive 'environment with spaces'
        New-Item -ItemType Directory -Path (Join-Path $environment 'Scripts') -Force | Out-Null
        $environmentPython = Join-Path $environment 'Scripts/python.exe'
        Set-Content -LiteralPath $environmentPython -Value ''
    }
    It 'uses the active environment even if PATH points elsewhere' {
        Resolve-UpdatePythonInterpreter -ActiveEnvironment $environment | Should -Be $environmentPython
    }
    It 'gives explicit selection priority over an active environment' {
        Resolve-UpdatePythonInterpreter -RequestedExecutable $hostExe -ActiveEnvironment $environment | Should -Be $hostExe
    }
    It 'fails for an invalid explicit target instead of falling back' {
        { Resolve-UpdatePythonInterpreter -RequestedExecutable 'missing-python-abc123.exe' } | Should -Throw
    }
    It 'fails for a broken active environment instead of updating global Python' {
        { Resolve-UpdatePythonInterpreter -ActiveEnvironment (Join-Path $TestDrive 'missing') } | Should -Throw
    }
    It 'preserves the user parameter while pinning the probed interpreter' {
        $PythonExecutable = $hostExe
        $script:CommandPaths = @{}
        Mock Invoke-TimedExternalCommand { [pscustomobject]@{ Success=$true; Output=(@{executable=$hostExe;version='3.12';prefix='selected';sites=@()} | ConvertTo-Json); Error='' } }
        Initialize-PythonTarget
        $PythonExecutable | Should -Be $hostExe
        $script:PythonTarget | Should -Be $hostExe
        Should -Invoke Invoke-TimedExternalCommand -Times 1 -ParameterFilter { $FilePath -eq $hostExe -and $Arguments[0] -eq '-B' }
    }
}

Describe 'Python update routing' {
    BeforeEach {
        $AuditOnly=$false
        $CommandTimeoutSeconds=30
        $NetworkRetryCount=1
        $script:PythonTarget='C:\selected environment\python.exe'
        $script:PythonEnvironment=[pscustomobject]@{sites=@()}
        $script:Capabilities=@{python=$true;pipx=$false}
        $script:SectionResults=New-Object 'System.Collections.Generic.List[object]'
        Mock Should-RunPhase { $true }
        Mock Invoke-CommandWithRetry { [pscustomobject]@{Success=$true;ExitCode=0;Output='[]';Error='';Attempts=1} }
        Mock Invoke-TimedExternalCommand { [pscustomobject]@{Success=$true;ExitCode=0;Output='';Error=''} }
    }
    It 'routes every pip operation through the pinned interpreter' {
        Update-PythonPackages
        $script:SectionResults[0].Status | Should -Be 'Success'
        Should -Invoke Invoke-CommandWithRetry -Times 2 -ParameterFilter { $FilePath -eq 'C:\selected environment\python.exe' -and $Arguments[0] -eq '-m' -and $Arguments[1] -eq 'pip' }
        Should -Invoke Invoke-TimedExternalCommand -Times 2 -ParameterFilter { $FilePath -eq 'C:\selected environment\python.exe' }
    }
    It 'performs no pip commands in audit mode' {
        $AuditOnly=$true
        Update-PythonPackages
        Should -Invoke Invoke-CommandWithRetry -Times 0
        Should -Invoke Invoke-TimedExternalCommand -Times 0
    }
}

Describe 'Command execution' {
    BeforeEach { $script:CommandPaths = @{}; $CommandTimeoutSeconds = 10 }
    It 'preserves spaces, embedded quotes, and trailing backslashes' {
        $echoFile = Join-Path $TestDrive 'echo arguments.ps1'
        Set-Content -LiteralPath $echoFile -Value 'ConvertTo-Json -InputObject @($args) -Compress'
        $result = Invoke-TimedExternalCommand -FilePath $hostExe -Arguments @('-NoProfile','-File',$echoFile,'two words','a"b','C:\some folder\')
        $result.Success | Should -BeTrue
        $values = $result.Output | ConvertFrom-Json
        $values.Count | Should -Be 3
        $values[0] | Should -Be 'two words'
        $values[1] | Should -Be 'a"b'
        $values[2] | Should -Be 'C:\some folder\'
    }
    It 'encodes an empty native argument explicitly' { ConvertTo-NativeArgument '' | Should -Be '""' }
    It 'returns failure and terminates a timed-out child' {
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $result = Invoke-TimedExternalCommand -FilePath $hostExe -Arguments @('-NoProfile','-Command','Start-Sleep 20') -TimeoutSeconds 1
        $result.TimedOut | Should -BeTrue
        $result.Success | Should -BeFalse
        $timer.Elapsed.TotalSeconds | Should -BeLessThan 10
    }
    It 'runs a cmd wrapper from a path with spaces and preserves its exit code' {
        $wrapper = Join-Path $TestDrive 'test command.cmd'
        Set-Content -LiteralPath $wrapper -Value @('@echo off','echo %~1','exit /b 23')
        $result = Invoke-TimedExternalCommand -FilePath $wrapper -Arguments @('two words')
        $result.Output | Should -Be 'two words'
        $result.ExitCode | Should -Be 23
    }
}

Describe 'Discovery failure handling' {
    BeforeEach { $script:Capabilities=@{}; $script:CommandPaths=@{}; $CommandTimeoutSeconds=30 }
    It 'falls back when the structured provider is missing and recognizes the no-update exit code' {
        Mock Invoke-TimedExternalCommand {
            if ($FilePath -eq 'winget') { return [pscustomobject]@{ Success=$false;ExitCode=-1978335189;Output='';Error='' } }
            [pscustomobject]@{ Success=$false;ExitCode=20;Output='';Error='' }
        }
        $result = Get-WingetUpgradeDiscovery
        $result.Success | Should -BeTrue
        $result.Packages.Count | Should -Be 0
        Should -Invoke Invoke-TimedExternalCommand -Times 2
    }
    It 'reports CLI discovery errors as failures' {
        Mock Invoke-TimedExternalCommand { [pscustomobject]@{Success=$false;ExitCode=1;Output='';Error='Network unavailable'} }
        (Get-WingetUpgradeDiscovery).Success | Should -BeFalse
    }
    It 'does not call the CLI when structured discovery returns zero packages' {
        Mock Invoke-TimedExternalCommand { [pscustomobject]@{ Success=$true;ExitCode=0;Output='{"Packages":[]}';Error='' } }
        (Get-WingetUpgradeDiscovery).Success | Should -BeTrue
        Should -Invoke Invoke-TimedExternalCommand -Times 1
    }
}

Describe 'Categories and checkpoints' {
    BeforeEach {
        $Mode='Fast'; $SkipHardware=$false; $Resume=$false; $AuditOnly=$false
        $script:SelectedCategories=@('All')
        $script:CompletedSteps=New-Object 'System.Collections.Generic.List[string]'
        $script:SectionResults=New-Object 'System.Collections.Generic.List[object]'
        $script:StepIndex=0
        Mock Save-ResumeState {}
    }
    It 'omits Windows updates in Fast mode' { Should-RunPhase Windows | Should -BeFalse }
    It 'runs package phases in Fast mode' { Should-RunPhase Packages | Should -BeTrue }
    It 'honors explicit category filtering' {
        $script:SelectedCategories=@('Tools')
        Should-RunPhase Packages | Should -BeFalse
    }
    It 'skips an already completed checkpoint when resuming' {
        $Resume=$true
        $script:CompletedSteps.Add('Example')
        Invoke-UpdateStep -Name Example -Phase Packages -Action { throw 'Must not execute' }
        Should -Invoke Save-ResumeState -Times 0
    }
    It 'saves a checkpoint after executing a selected step' {
        Invoke-UpdateStep -Name Example -Phase Packages -Action { Add-SectionResult -Name Example -Status Success; 'performed' } | Should -Be 'performed'
        Should -Invoke Save-ResumeState -Times 1 -ParameterFilter { $LastCompletedStep -eq 'Example' }
    }
}

Describe 'Batch launcher' {
    It 'forwards NoPause and quoted paths and preserves the script exit code' {
        $launchDir = Join-Path $TestDrive 'launcher with spaces'
        New-Item -ItemType Directory -Path $launchDir | Out-Null
        Copy-Item (Join-Path $repo 'UpdateAll.bat') $launchDir
        Set-Content (Join-Path $launchDir 'UpdateAll.ps1') -Value 'param([switch]$NoPause,[string]$PythonExecutable); if (-not $NoPause -or $PythonExecutable -ne "C:\some path\python.exe") { exit 99 }; exit 23'
        $script:CommandPaths=@{}
        $result=Invoke-TimedExternalCommand -FilePath (Join-Path $launchDir 'UpdateAll.bat') -Arguments @('-NoPause','-PythonExecutable','C:\some path\python.exe') -TimeoutSeconds 10
        $result.TimedOut | Should -BeFalse
        $result.ExitCode | Should -Be 23
    }
}
