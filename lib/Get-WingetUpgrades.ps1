# Runs in a bounded child process. Never installs modules or packages.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try {
    if (-not (Get-Module -ListAvailable Microsoft.WinGet.Client)) { exit 20 }
    Import-Module Microsoft.WinGet.Client -ErrorAction Stop
    $packages = @(Get-WinGetPackage -ErrorAction Stop | Where-Object IsUpdateAvailable |
        Select-Object Name, Id, Source)
    [pscustomobject]@{ Packages=$packages } | ConvertTo-Json -Depth 4 -Compress
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
