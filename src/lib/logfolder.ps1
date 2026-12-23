# ------------------------------------------------------------ log folder ----
# Checks a log folder typed or pasted into the settings, before it is added.
# Shared: Clawdbot's lib\logfolder.ps1 is a copy of LocalTokens' src\lib\logfolder.ps1.

# A folder the reader understands holds files named 2026-12-22.1.log, directly or in
# month folders (2026-12). Looks no deeper, so a pasted C:\ is refused quickly.
function Test-LogFolder([string]$dir) {
    $places = @($dir) + @(Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    foreach ($p in $places) {
        foreach ($f in Get-ChildItem -LiteralPath $p -Filter *.log -File -ErrorAction SilentlyContinue) {
            if ($f.Name -match '^\d{4}-\d{2}-\d{2}\.\d+\.log$') { return $true }
        }
    }
    return $false
}

# $text - what was pasted; $known - the folders already read.
# Returns @{ dir; problem }; problem is '' or 'empty', 'missing', 'nologs', 'known'.
function Resolve-LogFolder([string]$text, [string[]]$known) {
    # Explorer's "Copy as path" puts quotes around the path.
    $p = [Environment]::ExpandEnvironmentVariables($text.Trim().Trim('"').Trim())
    if (-not $p) { return @{ dir = ''; problem = 'empty' } }
    try {
        if (-not [System.IO.Path]::IsPathRooted($p)) { return @{ dir = $p; problem = 'missing' } }
        $p = [System.IO.Path]::GetFullPath($p)
    } catch { return @{ dir = $p; problem = 'missing' } }
    if ([System.IO.File]::Exists($p)) { $p = [System.IO.Path]::GetDirectoryName($p) }   # a log file: its folder
    if (-not [System.IO.Directory]::Exists($p)) { return @{ dir = $p; problem = 'missing' } }
    if ($p.Length -gt 3) { $p = $p.TrimEnd('\', '/') }
    # One month's folder would go quiet next month: take the folder above it.
    if ([System.IO.Path]::GetFileName($p) -match '^\d{4}-\d{2}$') { $p = [System.IO.Path]::GetDirectoryName($p) }
    # The server's own folder: its logs are in server-logs.
    $inner = [System.IO.Path]::Combine($p, 'server-logs')
    if ([System.IO.Directory]::Exists($inner)) { $p = $inner }
    # Folders are read with their subfolders, so one inside another would count twice.
    $me = $p.TrimEnd('\') + '\'
    foreach ($k in $known) {
        if (-not $k) { continue }
        $other = $k.TrimEnd('\', '/') + '\'
        if ($me.StartsWith($other, 'OrdinalIgnoreCase') -or $other.StartsWith($me, 'OrdinalIgnoreCase')) {
            return @{ dir = $p; problem = 'known' }
        }
    }
    if (-not (Test-LogFolder $p)) { return @{ dir = $p; problem = 'nologs' } }
    return @{ dir = $p; problem = '' }
}
