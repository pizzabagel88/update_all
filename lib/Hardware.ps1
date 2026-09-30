# Function library: dot-sourced by UpdateAll.ps1 to share run context. Importing does not run updates.

function Update-Steam {
    if (-not (Should-RunPhase 'Hardware') -or $SkipSteam) { return }

    Write-Section 'Checking Steam...'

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

    Write-Section 'Launching vendor update utilities if installed...'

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

    Write-Section 'Checking motherboard BIOS version (read-only)...'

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

    Write-Section 'Checking SSD firmware...'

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

        $healthChecks = 0
        Write-Host '  Reading storage reliability counters...' -ForegroundColor Gray
        try {
            foreach ($physicalDisk in @(Get-PhysicalDisk -ErrorAction Stop)) {
                $counter = $physicalDisk | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
                if (-not $counter) { continue }
                $healthChecks++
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
            if ($healthChecks -gt 0) {
                Add-SectionResult -Name 'SSD Firmware' -Status Success -Details "Storage health checked on $healthChecks drive(s); no reported health issues. Vendor firmware check unavailable."
            } else {
                Add-SectionResult -Name 'SSD Firmware' -Status ExpectedLimit -Details 'Storage health counters and vendor firmware tools unavailable'
            }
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

    Write-Section 'Checking graphics driver versions online...'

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

    Write-Section 'Checking monitor drivers...'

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
