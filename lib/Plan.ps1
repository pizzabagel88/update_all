function Get-UpdatePlan {
    $steps = @(
        [pscustomobject]@{ Name='Inventory Snapshots'; Phase='Snapshots'; Enabled=(-not ($SkipInventory -and $SkipWingetExport)); Action={ Export-InventorySnapshots } }
        [pscustomobject]@{ Name='WinGet Packages'; Phase='Packages'; Enabled=$true; Action={ Update-WingetPackages } }
        [pscustomobject]@{ Name='Python Packages'; Phase='Packages'; Enabled=$true; Action={ Update-PythonPackages } }
        [pscustomobject]@{ Name='Windows Update'; Phase='Windows'; Enabled=(-not $SkipWindowsUpdate); Action={ Update-WindowsAndDrivers } }
        [pscustomobject]@{ Name='Common Package Managers'; Phase='Packages'; Enabled=$true; Action={ Update-CommonPackageManagers } }
        [pscustomobject]@{ Name='.NET and Rust Tooling'; Phase='Tools'; Enabled=$true; Action={ Update-DotNetAndRust } }
        [pscustomobject]@{ Name='Additional Python Tools'; Phase='Tools'; Enabled=$true; Action={ Update-AdditionalPythonTools } }
        [pscustomobject]@{ Name='Microsoft Store Coverage'; Phase='Core'; Enabled=$true; Action={ Update-MicrosoftStoreApps } }
        [pscustomobject]@{ Name='WSL Components'; Phase='Packages'; Enabled=(-not $SkipWSL); Action={ Update-WSLDistros } }
        [pscustomobject]@{ Name='Defender Signatures'; Phase='Core'; Enabled=(-not $SkipDefender); Action={ Update-DefenderSignatures } }
        [pscustomobject]@{ Name='Apt Packages'; Phase='Packages'; Enabled=(-not $SkipApt); Action={ Update-Apt } }
        [pscustomobject]@{ Name='PowerShell Help'; Phase='Tools'; Enabled=(-not $SkipPowerShellHelp); Action={ Update-PowerShellHelp } }
        [pscustomobject]@{ Name='PowerShell Platform'; Phase='Tools'; Enabled=(-not $SkipPowerShell7); Action={ Update-PowerShellPlatform } }
        [pscustomobject]@{ Name='Docker Desktop'; Phase='Tools'; Enabled=(-not $SkipDocker); Action={ Update-DockerDesktop } }
        [pscustomobject]@{ Name='Ollama Models'; Phase='Tools'; Enabled=(-not $SkipOllama); Action={ Update-OllamaModels } }
        [pscustomobject]@{ Name='System State'; Phase='Core'; Enabled=$true; Action={ Report-SystemState } }
        [pscustomobject]@{ Name='Steam'; Phase='Hardware'; Enabled=(-not $SkipSteam); Action={ Update-Steam } }
        [pscustomobject]@{ Name='Vendor Utilities'; Phase='Hardware'; Enabled=(-not $SkipVendorUtilities); Action={ Update-VendorUtilities } }
        [pscustomobject]@{ Name='BIOS Check'; Phase='Hardware'; Enabled=$true; Action={ Check-BIOS } }
        [pscustomobject]@{ Name='SSD Firmware'; Phase='Hardware'; Enabled=$true; Action={ Check-SSDFirmware } }
        [pscustomobject]@{ Name='GPU Driver Check'; Phase='Hardware'; Enabled=$true; Action={ Check-GPUDrivers } }
        [pscustomobject]@{ Name='Monitor Driver Check'; Phase='Hardware'; Enabled=$true; Action={ Check-MonitorDrivers } }
    )
    foreach ($step in $steps) {
        if (-not $step.Enabled -or -not (Should-RunPhase $step.Phase)) { continue }
        if ($Resume -and $script:CompletedSteps -contains $step.Name) {
            Write-Info ("Resume: already completed {0}" -f $step.Name)
            continue
        }
        $step
    }
}
