BeforeAll {
    $repo = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repo 'UpdateAll.Core.psm1') -Force
    foreach ($library in @('Runtime','State','Plan','Discovery','Packages','PythonUpdates')) { . (Join-Path $repo "lib/$library.ps1") }
}

Describe 'Python dependency regressions from the pasted log' {
    BeforeEach {
        $AuditOnly=$false; $CommandTimeoutSeconds=30; $NetworkRetryCount=3
        $script:PythonTarget='C:\selected\python.exe'
        $script:PythonEnvironment=[pscustomobject]@{sites=@()}
        $script:Capabilities=@{pipx=$false}
        $script:SectionResults=New-Object 'System.Collections.Generic.List[object]'
        $script:existingConflict='pypowsybl-jupyter 1.3.0 has requirement anywidget==0.9.18, but you have anywidget 0.11.0.'
        Mock Should-RunPhase { $true }
        Mock Invoke-CommandWithRetry {
            if ($Arguments -contains '--outdated') { return [pscustomobject]@{Success=$true;Output='[{"name":"filelock","version":"1.0"}]';Error='';ExitCode=0} }
            [pscustomobject]@{Success=$true;Output='';Error='';ExitCode=0}
        }
        Mock Invoke-TimedExternalCommand {
            if ($Arguments -contains 'check') { return [pscustomobject]@{Success=$false;Output=$script:existingConflict;Error='';ExitCode=1} }
            [pscustomobject]@{Success=$true;Output='';Error='';ExitCode=0}
        }
    }
    It 'retains an unrelated update when the pre-existing conflict is unchanged' {
        Update-PythonPackages
        $script:SectionResults[0].Details | Should -Match 'Packages updated: 1'
        $script:SectionResults[0].Details | Should -Match 'anywidget'
        $script:SectionResults[0].Status | Should -Be Partial
        Should -Invoke Invoke-TimedExternalCommand -Times 0 -ParameterFilter { $Arguments -contains '--force-reinstall' }
    }
    It 'restores only the candidate when it introduces an additional conflict' {
        Mock Invoke-TimedExternalCommand {
            $message=$script:existingConflict
            if ($Activity -eq 'dependency validation after filelock') { $message += "`nconsumer 1.0 has requirement filelock<2, but you have filelock 2.0." }
            if ($Arguments -contains 'check') { return [pscustomobject]@{Success=$false;Output=$message;Error='';ExitCode=1} }
            [pscustomobject]@{Success=$true;Output='';Error='';ExitCode=0}
        }
        Update-PythonPackages
        $script:SectionResults[0].Details | Should -Match 'Packages updated: 0; blocked/failed: 1'
        $script:SectionResults[0].Status | Should -Be Partial
        Should -Invoke Invoke-TimedExternalCommand -Times 1 -ParameterFilter { $Arguments -contains '--force-reinstall' -and $Arguments -contains '--no-deps' -and $Arguments -contains 'filelock==1.0' }
        Should -Invoke Invoke-TimedExternalCommand -Times 1 -ParameterFilter { $Activity -eq 'validate rollback of filelock' }
    }
    It 'stops subsequent updates when rollback cannot be validated' {
        Mock Invoke-CommandWithRetry {
            if ($Arguments -contains '--outdated') { return [pscustomobject]@{Success=$true;Output='[{"name":"filelock","version":"1.0"},{"name":"ruff","version":"1.0"}]';Error='';ExitCode=0} }
            [pscustomobject]@{Success=$true;Output='';Error='';ExitCode=0}
        }
        Mock Invoke-TimedExternalCommand {
            $message=$script:existingConflict
            if ($Activity -like '*filelock*') { $message += "`nconsumer 1.0 has requirement filelock<2, but you have filelock 2.0." }
            if ($Arguments -contains 'check') { return [pscustomobject]@{Success=$false;Output=$message;Error='';ExitCode=1} }
            [pscustomobject]@{Success=$true;Output='';Error='';ExitCode=0}
        }
        Update-PythonPackages
        $script:SectionResults[0].Details | Should -Match 'remaining Python updates stopped'
        Should -Invoke Invoke-CommandWithRetry -Times 0 -ParameterFilter { $Arguments -contains 'ruff' }
    }
    It 'logs the full installer error instead of only a package name' {
        Mock Invoke-CommandWithRetry {
            if ($Arguments -contains '--outdated') { return [pscustomobject]@{Success=$true;Output='[{"name":"wcwidth","version":"1.0"}]';Error='';ExitCode=0} }
            if ($Arguments -contains 'wcwidth') { return [pscustomobject]@{Success=$false;Output='';Error='ERROR: Access denied: wcwidth.pyd';ExitCode=1} }
            [pscustomobject]@{Success=$true;Output='';Error='';ExitCode=0}
        }
        Update-PythonPackages
        $script:SectionResults[0].Details | Should -Match 'Access denied: wcwidth.pyd'
    }
    It 'does not mutate packages when pip check itself cannot run' {
        Mock Invoke-TimedExternalCommand { [pscustomobject]@{Success=$false;Output='';Error='No module named pip';ExitCode=1} }
        Update-PythonPackages
        $script:SectionResults[0].Status | Should -Be Failed
        Should -Invoke Invoke-CommandWithRetry -Times 0
    }
}

Describe 'Selective pip retries' {
    BeforeEach { $CommandTimeoutSeconds=30; Mock Start-Sleep {} }
    It 'does not retry a deterministic installation error' {
        Mock Invoke-TimedExternalCommand { [pscustomobject]@{Success=$false;Output='';Error='Access denied';ExitCode=1} }
        $result=Invoke-CommandWithRetry -FilePath python -MaxAttempts 3 -RetryOnlyTransient
        $result.Attempts | Should -Be 1
        Should -Invoke Start-Sleep -Times 0
    }
    It 'retries a recognized transient connection failure' {
        Mock Invoke-TimedExternalCommand { [pscustomobject]@{Success=$false;Output='';Error='ConnectionResetError';ExitCode=1} }
        (Invoke-CommandWithRetry -FilePath python -MaxAttempts 3 -RetryOnlyTransient).Attempts | Should -Be 3
        Should -Invoke Start-Sleep -Times 2
    }
}

Describe 'pnpm environment recovery' {
    BeforeEach {
        $AuditOnly=$false; $NetworkRetryCount=3
        $script:Capabilities=@{choco=$false;scoop=$false;npm=$false;pnpm=$true;yarn=$false}
        $script:CommandPaths=@{pnpm='pnpm'}
        $script:SectionResults=New-Object 'System.Collections.Generic.List[object]'
        Mock Should-RunPhase { $true }
        Mock Write-Host {}
    }
    It 'runs setup, refreshes environment, and updates after the global-bin PATH error' {
        $script:pnpmProbe=0
        Mock Invoke-TimedExternalCommand {
            if ($Arguments[0] -eq 'bin') {
                $script:pnpmProbe++
                if ($script:pnpmProbe -eq 1) { return [pscustomobject]@{Success=$false;Output='';Error='configured global bin directory is not in PATH';ExitCode=1} }
                return [pscustomobject]@{Success=$true;Output='C:\pnpm\bin';Error='';ExitCode=0}
            }
            [pscustomobject]@{Success=$true;Output='';Error='';ExitCode=0}
        }
        Mock Invoke-ExternalCommand { [pscustomobject]@{Success=$true;ExitCode=0} }
        Update-CommonPackageManagers
        $script:SectionResults[0].Status | Should -Be Success
        Should -Invoke Invoke-TimedExternalCommand -Times 1 -ParameterFilter { $Arguments[0] -eq 'setup' }
        Should -Invoke Invoke-TimedExternalCommand -Times 2 -ParameterFilter { $Arguments[0] -eq 'bin' }
        Should -Invoke Invoke-ExternalCommand -Times 1 -ParameterFilter { $RetryOnlyTransient }
    }
    It 'reports an unrecoverable setup error without attempting the update' {
        Mock Invoke-TimedExternalCommand { [pscustomobject]@{Success=$false;Output='';Error='configured global bin directory is not in PATH';ExitCode=1} }
        Mock Invoke-ExternalCommand { throw 'must not update' }
        Update-CommonPackageManagers
        $script:SectionResults[0].Status | Should -Be Failed
        Should -Invoke Invoke-ExternalCommand -Times 0
    }
}

Describe 'Selected progress plan and resume outcomes' {
    BeforeEach {
        $Mode='All'; $Resume=$false; $AuditOnly=$false
        $script:SelectedCategories=@('All')
        $script:CompletedSteps=New-Object 'System.Collections.Generic.List[string]'
        $script:SectionResults=New-Object 'System.Collections.Generic.List[object]'
        $script:StepIndex=0; $script:StepTotal=2
        $script:StateRoot=Join-Path $TestDrive 'state'
        $script:ResumeFile=Join-Path $script:StateRoot 'resume-state.json'
    }
    It 'has 22 ordered update steps for the full run' {
        $steps=@(Get-UpdatePlan)
        $steps.Count | Should -Be 22
        $steps[0].Name | Should -Be 'Inventory Snapshots'
        $steps[-1].Name | Should -Be 'Monitor Driver Check'
    }
    It 'excludes category and switch skips from the total' {
        $script:SelectedCategories=@('Packages'); $SkipWSL=$true; $SkipApt=$true
        @(Get-UpdatePlan).Count | Should -Be 3
    }
    It 'excludes completed steps from a resumed total' {
        $Resume=$true; $script:CompletedSteps.Add('WinGet Packages')
        @(Get-UpdatePlan).Count | Should -Be 21
    }
    It 'prints sequential headings and leaves summary headings unnumbered' {
        Mock Write-Host {}
        foreach($name in @('First','Second')) {
            Invoke-UpdateStep -Name $name -Action { Write-Section 'Doing work'; Add-SectionResult -Name $name -Status Success }
        }
        Write-Section 'Summary'
        Should -Invoke Write-Host -Times 1 -ParameterFilter { $Object -match '\[1/2\] Doing work' }
        Should -Invoke Write-Host -Times 1 -ParameterFilter { $Object -match '\[2/2\] Doing work' }
        Should -Invoke Write-Host -Times 1 -ParameterFilter { $Object -match 'Summary' -and $Object -notmatch '\[\d+/\d+\]' }
    }
    It 'keeps partial steps out of completed checkpoints' {
        Invoke-UpdateStep -Name Python -Action { Add-SectionResult -Name Python -Status Partial -Details 'Existing conflict' }
        $saved=Get-Content $script:ResumeFile -Raw | ConvertFrom-Json
        $saved.SchemaVersion | Should -Be 2
        $saved.CompletedSteps | Should -Not -Contain Python
        $saved.SectionResults[0].Status | Should -Be Partial
    }
    It 'reloads successful outcomes and retries failed ones' {
        Invoke-UpdateStep -Name Good -Action { Add-SectionResult -Name Good -Status Success }
        Invoke-UpdateStep -Name Bad -Action { Add-SectionResult -Name Bad -Status Failed }
        $script:CompletedSteps.Clear(); $script:SectionResults.Clear(); $Resume=$true
        Import-ResumeState
        $script:CompletedSteps | Should -Contain Good
        $script:CompletedSteps | Should -Not -Contain Bad
    }
}
