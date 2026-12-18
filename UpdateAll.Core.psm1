# Pure helpers. Importing this module performs no updates or inventory checks.
function Resolve-UpdatePythonInterpreter {
    [CmdletBinding()]
    param([string]$RequestedExecutable, [string]$ActiveEnvironment)

    if ($RequestedExecutable) {
        if (Test-Path -LiteralPath $RequestedExecutable -PathType Leaf) {
            return (Resolve-Path -LiteralPath $RequestedExecutable).Path
        }
        $command = Get-Command $RequestedExecutable -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command) { return $command.Source }
        throw "PythonExecutable '$RequestedExecutable' was not found."
    }
    if ($ActiveEnvironment) {
        foreach ($relative in @('Scripts\python.exe','python.exe')) {
            $candidate = Join-Path $ActiveEnvironment $relative
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return (Resolve-Path -LiteralPath $candidate).Path }
        }
        throw "Active Python environment '$ActiveEnvironment' has no python.exe. Select -PythonExecutable explicitly."
    }
    $command = Get-Command python -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
}

function ConvertFrom-WingetUpgradeOutput {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][AllowEmptyString()][string]$Output,
          [ValidateSet('Json','Table')][string]$Format = 'Table')

    if ($Format -eq 'Json') {
        $envelope = $Output | ConvertFrom-Json -ErrorAction Stop
        if (-not $envelope.PSObject.Properties['Packages']) { throw 'Invalid WinGet discovery response: Packages is missing.' }
        foreach ($row in @($envelope.Packages)) {
            if (-not $row.Id -or -not $row.Name -or -not $row.Source) { throw 'Incomplete WinGet package identity.' }
            [pscustomobject]@{ Name=[string]$row.Name; Id=[string]$row.Id; Source=[string]$row.Source }
        }
        return
    }

    # Locate the separator, ignoring progress output and localized headings.
    $text = $Output -replace '\x1B\[[0-?]*[ -/]*[@-~]', ''
    $inTable = $false
    foreach ($line in ($text -split '\r?\n')) {
        if ($line -match '^\s*-{5,}\s*$') { $inTable = $true; continue }
        if (-not $inTable) { continue }
        if ([string]::IsNullOrWhiteSpace($line)) { break }
        $match = [regex]::Match($line, '^(.+?)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s*$')
        $id = $match.Groups[2].Value
        $source = $match.Groups[5].Value
        if (-not $match.Success -or $id -notmatch '^(?:[A-Za-z0-9_+-]+\.[A-Za-z0-9._+-]+|[A-Z0-9]{12,})$') {
            if ($line -match '^\s*\d+\s') { break }
            throw "Unrecognized WinGet row: $line"
        }
        # Truncated or ambiguous IDs must never be passed to an installer.
        if ($id -match '\.\.\.|\u2026' -or $id -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*$' -or $source -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
            throw "Unsafe or truncated WinGet identity: $line"
        }
        [pscustomobject]@{ Name=$match.Groups[1].Value.Trim(); Id=$id; Source=$source }
    }
    if (-not $inTable) { throw 'WinGet output did not contain a recognizable package table.' }
}

Export-ModuleMember -Function Resolve-UpdatePythonInterpreter, ConvertFrom-WingetUpgradeOutput
