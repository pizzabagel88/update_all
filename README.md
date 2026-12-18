# System Update Script v4.2.0

A comprehensive PowerShell script for updating Windows systems, package managers, and development tools.

Version 4.2.0 adds concurrent run-boundary snapshots, dependency-safe Python updates, PowerShell 7/resource maintenance, native Docker Desktop checks, multi-distribution WSL package updates, and storage reliability reporting.

## Features

Automatically updates:
- **WinGet** - Windows Package Manager sources and all packages
- **Desktop Apps** - Explicit update coverage for Devin, Antigravity IDE, Perplexity, Claude, and Bambu Studio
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
| `PythonExecutable` | String | discovered `python` | Select the exact Python interpreter whose pip packages are updated |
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

When multiple Python installations are present, the script reports the exact interpreter, version, and environment it will use. Selection order is `-PythonExecutable`, the active `VIRTUAL_ENV` or `CONDA_PREFIX`, then `python` on PATH. Invalid explicit targets and broken active environments stop the run instead of selecting another Python. The selected interpreter is used for all pip operations and snapshots. Other Python installations are left alone; `pipx` remains a separate application manager.

The batch launcher forwards all supplied parameters and preserves the updater's exit code. PowerShell controls the single end-of-run pause; use `UpdateAll.bat -NoPause` for automation. It uses Windows PowerShell 5.1 and reports privilege limitations through the script's preflight checks.

Read-only WinGet discovery uses the installed `Microsoft.WinGet.Client` module when available. It does not install that module automatically. If structured discovery is unavailable, it parses the CLI upgrade table after its separator, preserves each package's source, and rejects malformed or truncated identities. The update phase does not depend on that text table: it uses WinGet's native all-installed-packages operation so long IDs and newly installed applications are handled automatically.

Installed applications are discovered dynamically. Every upgrade offered by WinGet is applied individually, regardless of whether the app existed when this script was written. This automatically covers apps such as Devin, Antigravity IDE, Claude, and Bambu Studio when their publishers expose updates through WinGet. The Microsoft Store phase requests a system-wide update scan for every installed Store/MSIX app, which covers apps such as Perplexity without hardcoded package names. Apps whose publishers provide neither a WinGet/Store package nor a supported package-manager or self-update interface cannot be updated safely by a generic script.

### Select a Python environment
```powershell
.\UpdateAll.ps1 -PythonExecutable 'C:\Projects\My App\.venv\Scripts\python.exe'
.\UpdateAll.bat -AuditOnly -NoPause -PythonExecutable 'C:\Program Files\Python312\python.exe'
```

## Development

`UpdateAll.ps1` owns parameters, run state, and orchestration. `UpdateAll.Core.psm1` contains the parsing and interpreter-selection helpers. The function libraries under `lib` separate runtime commands, state/snapshots, package managers, hardware checks, system updates, and discovery. They are dot-sourced so existing run context is shared; loading them does not start maintenance.

CI runs PSScriptAnalyzer and Pester 5.7.1 on PowerShell 7 and Windows PowerShell 5.1. Tests cover discovery fallbacks, malformed output, Python selection, argument quoting, command timeouts, categories, checkpoints, and the batch launcher without installing updates. To run locally with Pester 5 installed:
```powershell
Import-Module Pester -MinimumVersion 5.7.1
Invoke-Pester .\tests -CI
```

Package-changing phases record before/after inventories in `package-versions-{timestamp}.json`. Interrupted runs keep a checkpoint under `%LOCALAPPDATA%\UpdateAll`; use `-Resume` after interruption or reboot. Only successful steps are skipped on resume; partial, failed, skipped, and limited steps are rechecked. Legacy checkpoints without per-step outcomes are rerun. A completed run exits with code `1` if any section has status `Failed` or `Partial`, otherwise `0`.

Progress numbers are calculated from the selected update steps: `[1/N]` through `[N/N]`. Preflight, version snapshots, summary, and usage hints are unnumbered. Modes, categories, skip switches, and resumed steps change the total automatically.

Python validation compares each candidate with the existing dependency issues. An unrelated pre-existing conflict no longer triggers repeated rollbacks. Package upgrades and rollbacks use `--no-deps`, so a candidate needing coordinated dependency upgrades is deferred and reported. Rollbacks are validated before proceeding. Full pip errors are logged, and only recognized transient connection failures are retried. Existing dependency conflicts and `~` distribution remnants are reported with details; they are not silently removed or repaired.

If pnpm is installed but its configured global bin directory is missing from the current process PATH, the updater runs `pnpm setup` once, refreshes the process environment, verifies `pnpm bin -g`, and then continues. Deterministic pnpm configuration errors are reported immediately instead of being retried as network failures.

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
