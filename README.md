# System Update Script v4.2.0

A comprehensive PowerShell script for updating Windows systems, package managers, and development tools.

Version 4.2.0 adds concurrent run-boundary snapshots, dependency-safe Python updates, PowerShell 7/resource maintenance, native Docker Desktop checks, multi-distribution WSL package updates, and storage reliability reporting.

## Features

Automatically updates:
- **WinGet** - Windows Package Manager sources and all packages
- **Python** - pip and all outdated packages
- **Windows Update** - Windows and Microsoft updates including drivers
- **Chocolatey** - All packages
- **Scoop** - All packages
- **npm** - Global packages
- **pnpm** - Global packages
- **Yarn** - Global packages
- **.NET** - Global tools (if SDK is installed)
- **Rust/Cargo** - Installed binaries via cargo-install-update
- **Poetry** - Python dependency manager
- **uv** - Modern Python package installer
- **Steam** - Games and client
- **Vendor Utilities** - Lenovo Vantage, Dell Update, etc.
- **Monitor Drivers** - Detects connected monitors, including Deco Gear DGEVOLUTION495K, and verifies signed drivers covered by Windows Update
- **Microsoft Store** - Apps and coverage
- **WSL** - WSL component updates
- **Windows Defender** - Signature updates
- **Ollama** - AI model updates
- **apt** - Package updates in WSL
- **PowerShell Help** - Help file updates

## Usage

### Basic Usage
```powershell
.\UpdateAll.ps1
```

### Run with Batch File
```batch
UpdateAll.bat
```

## Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `Mode` | String | `All` | Update mode: `Fast`, `Full`, `Drivers`, `All` |
| `AuditOnly` | Switch | `false` | Dry run - shows what would be updated without making changes |
| `PromptForRiskyActions` | Switch | `false` | Prompt before risky operations like Windows Update |
| `SkipVendorUtilities` | Switch | `false` | Skip vendor utility updates (Lenovo, Dell, etc.) |
| `SkipSteam` | Switch | `false` | Skip Steam updates |
| `SkipWindowsUpdate` | Switch | `false` | Skip Windows Update and driver updates |
| `SkipWebLookup` | Switch | `false` | Skip web-based version lookups |
| `SkipWingetExport` | Switch | `false` | Skip winget package export to snapshot |
| `SkipInventory` | Switch | `false` | Skip machine inventory snapshot |
| `SkipWSL` | Switch | `false` | Skip WSL component updates |
| `SkipDefender` | Switch | `false` | Skip Windows Defender signature updates |
| `SkipOllama` | Switch | `false` | Skip Ollama model updates |
| `SkipApt` | Switch | `false` | Skip apt package updates in WSL |
| `SkipPowerShellHelp` | Switch | `false` | Skip PowerShell help updates |
| `SkipPowerShell7` | Switch | `false` | Skip PowerShell 7 installation/update and PowerShell resource updates |
| `SkipDocker` | Switch | `false` | Skip Docker Desktop health and update checks |
| `SkipHardware` | Switch | `false` | Skip the final Steam, OEM, BIOS, SSD, and GPU hardware phase |
| `InteractiveMenu` | Switch | `false` | Choose categories interactively; pressing Enter selects all |
| `Categories` | String[] | `All` | Run selected categories: Core, Packages, Tools, Windows, Snapshots, Hardware |
| `WhatNeedsUpdating` | Switch | `false` | Show available updates without installing anything |
| `Resume` | Switch | `false` | Continue after the last completed checkpoint |
| `CommandTimeoutSeconds` | Int | `1800` | Maximum runtime for each external command |
| `SnapshotCommandTimeoutSeconds` | Int | `30` | Maximum runtime for each package-version snapshot probe |
| `NetworkRetryCount` | Int | `3` | Network attempts with exponential backoff |
| `NoPause` | Switch | `false` | Exit without waiting for a keypress (recommended for automation) |
| `LogRetentionDays` | Int | `30` | Number of days to retain logs and snapshots |

## Modes

- **All** - Runs all update sections (default)
- **Fast** - Core, Packages, Tools, Snapshots only (skips Windows Update and drivers)
- **Full** - Core, Packages, Tools, Windows, Snapshots (includes Windows Update but not drivers)
- **Drivers** - Windows, Hardware, Snapshots, and Core only

Hardware checks run last and are enabled by default. Use `-SkipHardware` to omit them. The monitor check recognizes the Deco Gear DGEVOLUTION495K (`DISPLAY\VLK4900`); its signed generic driver is updated through the existing Windows Update driver pass because Deco Gear does not publish a separate driver package. The motherboard BIOS check is strictly informational: it never downloads, launches, or installs firmware.

## Examples

### Fast update (skip Windows Update)
```powershell
.\UpdateAll.ps1 -Mode Fast
```

### Audit only (dry run)
```powershell
.\UpdateAll.ps1 -AuditOnly -NoPause
```

### Skip Windows Update and vendor utilities
```powershell
.\UpdateAll.ps1 -SkipWindowsUpdate -SkipVendorUtilities
```

### Prompt before risky actions
```powershell
.\UpdateAll.ps1 -PromptForRiskyActions
```

### Choose categories interactively
```powershell
.\UpdateAll.ps1 -InteractiveMenu
```

### Report available updates without installing
```powershell
.\UpdateAll.ps1 -WhatNeedsUpdating -NoPause
```

### Resume an interrupted or pre-reboot run
```powershell
.\UpdateAll.ps1 -Resume
```

## Output

For normal (non-audit) runs, the script creates:
- **Logs**: `Desktop\Updater\logs\update-log-{timestamp}.txt` - Detailed transcript of all operations
- **Snapshots**: `Desktop\Updater\snapshots\inventory-{timestamp}.json` - Machine inventory and versions
- **Winget Export**: `Desktop\Updater\snapshots\winget-export-{timestamp}.json` - Winget package list

`AuditOnly` performs read-only checks and does not create, alter, or remove logs or snapshots.

Package-changing phases record before/after inventories in `package-versions-{timestamp}.json`. Interrupted runs keep a checkpoint under `%LOCALAPPDATA%\UpdateAll`; use `-Resume` after interruption or reboot. A completed run exits with code `1` if any section has status `Failed`, otherwise `0`.

## Requirements

- **PowerShell 5.1+** (built into Windows 10/11)
- **Administrator privileges** (required for Windows Update and some package managers)
- **Internet connection**

## Notes

- The script automatically detects which package managers are installed and only updates those present
- Some sections require administrator privileges (Windows Update, driver updates)
- Logs and snapshots are automatically cleaned up after 30 days (configurable)
- The script checks for pending reboots before and after updates
- WinGet updates now show progress indicators listing packages being upgraded

## Version History

### v4.1.1
- Added connected-monitor driver inspection and explicit Deco Gear DGEVOLUTION495K detection
- Confirmed Deco Gear monitor drivers are handled by the existing Microsoft Update driver pass

### v4.1.0
- Added command timeouts, network retries with exponential backoff, and failure exit codes
- Added before/after package-version snapshots and resumable checkpoints
- Added category selection, interactive menu, and `WhatNeedsUpdating` reporting
- Added shared inventory caching, concurrent hardware lookups, and concurrent WSL distro updates
- Moved optional hardware operations to the final phase and expanded OEM/GPU/SSD coverage
- Added PSScriptAnalyzer GitHub Actions CI

### v4.0.0
- Added a true no-write `AuditOnly` mode (no logs, snapshots, or retention cleanup)
- Added `NoPause` for automation and noninteractive runs
- Added WSL, Defender, Ollama, apt, and PowerShell help update sections
- Updated documentation and script naming

### v3.2.0
- Added WSL component updates (uses wsl --update)
- Added Windows Defender signature updates
- Added Ollama model updates
- Added apt package updates in WSL
- Added PowerShell help updates
- Added new skip parameters: SkipWSL, SkipDefender, SkipOllama, SkipApt, SkipPowerShellHelp
- Updated section numbering from 15 to 20 sections
- Added wsl and ollama to capability detection
- Fixed WSL to use wsl --update instead of non-existent distro upgrade command

### v3.1.1
- Fixed leaked boolean output from helper calls
- Fixed Python Packages final summary logic
- Added progress indicators for WinGet package updates (shows packages being upgraded)
- Behavior otherwise unchanged from v3.1.0

## License

This script is provided as-is for system maintenance purposes.
