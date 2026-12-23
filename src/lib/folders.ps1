# --------------------------------------------------------------- folders ----
# The "Log folders and llama.cpp" window. Log folders: paste a server-logs folder (llama.cpp, another LM Studio
# home) to have it read too. Saved as logDirs in config.json and applied at once.

$script:FoldersWin = $null
$script:FUI = @{}

$FolderProblems = @{
    empty   = 'Paste a folder path first.'
    missing = 'That folder does not exist.'
    nologs  = 'No readable logs there. Expected files named like 2026-12-22.1.log.'
    known   = 'That folder is already being read.'
}

function Set-LogDirs([string[]]$dirs) {
    $script:Cfg.logDirs = [string[]]@($dirs | Where-Object { $_ })
    Save-Config
    Sync-Sources -Now
    $script:DetKey = $null; $script:RpKey = $null
    Update-View
    Update-FolderList
}

function Add-LogFolder([string]$text) {
    $r = Resolve-LogFolder $text ([string[]]@(Find-LogSources | ForEach-Object { $_.dir }))
    if ($r.problem) { $script:FUI.Msg.Text = $FolderProblems[$r.problem]; return }
    $script:FUI.Msg.Text = ''
    $script:FUI.Path.Text = ''
    Set-LogDirs (@($script:Cfg.logDirs) + $r.dir)
}

function Remove-LogFolder([string]$dir) {
    $script:FUI.Msg.Text = ''
    Set-LogDirs @($script:Cfg.logDirs | Where-Object { [Environment]::ExpandEnvironmentVariables([string]$_).TrimEnd('\', '/') -ne $dir })
}

function New-FolderText([string]$text, [double]$size, [string]$brush) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text; $t.FontFamily = 'Segoe UI'; $t.FontSize = $size
    $t.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $brush)
    return $t
}

function Update-FolderList {
    if (-not $script:FoldersWin) { return }
    $list = $script:FUI.List
    $list.Children.Clear()
    $own = @($script:Cfg.logDirs | Where-Object { $_ } | ForEach-Object { [Environment]::ExpandEnvironmentVariables([string]$_).TrimEnd('\', '/') })
    foreach ($s in @(Find-LogSources)) {
        $mine = $own -contains $s.dir
        $row = New-Object System.Windows.Controls.DockPanel
        $row.Margin = New-Object System.Windows.Thickness 0, 0, 0, 7
        if ($mine) {
            $x = New-FolderText ([string][char]0x2715) 10 'Muted'
            $x.Style = $script:FoldersWin.FindResource('Btn')
            $x.ClearValue([System.Windows.Controls.TextBlock]::ForegroundProperty)   # the style's, for its hover
            $x.Padding = New-Object System.Windows.Thickness 8, 2, 2, 2
            $x.ToolTip = 'Stop reading this folder (the logs stay)'
            $x.Tag = $s.dir
            $x.add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; Remove-LogFolder ([string]$s.Tag) })
            [System.Windows.Controls.DockPanel]::SetDock($x, 'Right')
            [void]$row.Children.Add($x)
        }
        $box = New-Object System.Windows.Controls.StackPanel
        $note = $(if (-not (Test-Path -LiteralPath $s.dir)) { '  (not found)' } elseif (-not $mine) { '  (found automatically)' } else { '' })
        [void]$box.Children.Add((New-FolderText "$($s.name)$note" 10.5 'Text2'))
        $path = New-FolderText $s.dir 9.5 'Muted'
        $path.TextTrimming = 'CharacterEllipsis'; $path.ToolTip = $s.dir
        [void]$box.Children.Add($path)
        [void]$row.Children.Add($box)
        [void]$list.Children.Add($row)
    }
}

# llama.cpp's address and key file, asked for what is loaded (llamacpp.ps1).
function Save-LlamaServer {
    $script:Cfg.llamaUrl = $script:FUI.LlamaUrl.Text.Trim()
    $script:Cfg.llamaKeyFile = $script:FUI.LlamaKeyFile.Text.Trim().Trim('"')
    Save-Config
    Reset-LlamaProbe
    $script:FUI.LlamaNote.Text = 'Checking...'
}

function Update-LlamaNote {
    if ($script:FoldersWin -and -not ($script:LlamaTask -and $script:LlamaAt -eq [datetime]::MinValue -and $script:FUI.LlamaNote.Text -eq 'Checking...')) {
        $script:FUI.LlamaNote.Text = "Now: $(Get-LlamaSummary $script:Cfg.llamaUrl)"
    }
}

function Show-FoldersWindow {
    if ($script:FoldersWin) { [void]$script:FoldersWin.Activate(); return }
    [xml]$x = Get-Content -Raw -Encoding UTF8 (Join-Path $script:SrcRoot 'folders.xaml')
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $x))
    $w.Resources.MergedDictionaries.Add($win.Resources)   # the current theme's brushes
    foreach ($n in 'Root', 'Close', 'List', 'Path', 'Browse', 'Add', 'Msg', 'LlamaNote', 'LlamaUrl', 'LlamaKeyFile', 'LlamaSave') { $script:FUI[$n] = $w.FindName($n) }
    $script:FUI.Root.LayoutTransform = $UI.Root.LayoutTransform
    $w.Topmost = $win.Topmost
    $script:FoldersWin = $w
    $w.add_Closed({ $script:FoldersWin = $null })
    $w.add_KeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { $s.Close() } })
    $script:FUI.Root.add_MouseLeftButtonDown({ try { $script:FoldersWin.DragMove() } catch {} })
    $script:FUI.Close.add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; $script:FoldersWin.Close() })
    $script:FUI.Add.add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; Add-LogFolder $script:FUI.Path.Text })
    $script:FUI.Path.add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { $e.Handled = $true; Add-LogFolder $s.Text } })
    $script:FUI.Browse.add_MouseLeftButtonDown({
        param($s, $e)
        $e.Handled = $true
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        $dlg.Description = 'Folder with the server logs'
        $dlg.ShowNewFolderButton = $false
        if ($dlg.ShowDialog() -eq 'OK') { $script:FUI.Path.Text = $dlg.SelectedPath; Add-LogFolder $dlg.SelectedPath }
        $dlg.Dispose()
    })
    $script:FUI.LlamaUrl.Text = [string]$script:Cfg.llamaUrl
    $script:FUI.LlamaKeyFile.Text = [string]$script:Cfg.llamaKeyFile
    $script:FUI.LlamaSave.add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; Save-LlamaServer })
    foreach ($f in $script:FUI.LlamaUrl, $script:FUI.LlamaKeyFile) {
        $f.add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { $e.Handled = $true; Save-LlamaServer } })
    }
    Update-LlamaNote
    Update-FolderList
    $w.Show()
    [void]$w.Activate()
    [void]$script:FUI.Path.Focus()
}
