# EasyCLI — PowerShell adapter (Windows / pwsh on any OS)
# Same Rust engine as the zsh plugin. In-console menu under the prompt.

$script:EasyCliBin = if ($env:EASYCLI_BIN) { $env:EASYCLI_BIN } else { 'easycli' }
$script:EasyCliMaxLines = if ($env:EASYCLI_MAX_LINES) { [int]$env:EASYCLI_MAX_LINES } else { 8 }
$script:EasyCliEnabled = $false
$script:EasyCliMenuOpen = $false
$script:EasyCliSelected = 0
$script:EasyCliItems = @()
$script:EasyCliReplaceStart = 0
$script:EasyCliReplaceEnd = 0
$script:EasyCliPaintedLines = 0
$script:EasyCliDaemonStarted = $false

function Get-EasyCliBinary {
    if (Get-Command -Name $script:EasyCliBin -ErrorAction SilentlyContinue) {
        return (Get-Command $script:EasyCliBin).Source
    }
    $candidates = @(
        (Join-Path $env:USERPROFILE '.local\bin\easycli.exe'),
        (Join-Path $env:USERPROFILE '.local\bin\easycli'),
        (Join-Path $env:LOCALAPPDATA 'easycli\bin\easycli.exe'),
        (Join-Path $PSScriptRoot '..\..\target\release\easycli.exe'),
        (Join-Path $PSScriptRoot '..\..\target\release\easycli')
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return $null
}

function Start-EasyCliDaemon {
    if ($env:EASYCLI_NO_DAEMON) { return }
    if ($script:EasyCliDaemonStarted) { return }
    $bin = Get-EasyCliBinary
    if (-not $bin) { return }
    try {
        Start-Process -FilePath $bin -ArgumentList 'daemon' -WindowStyle Hidden -ErrorAction SilentlyContinue | Out-Null
        $script:EasyCliDaemonStarted = $true
    } catch { }
}

function Invoke-EasyCliQuery {
    param([string]$Buffer, [int]$Cursor)
    $bin = Get-EasyCliBinary
    if (-not $bin) { return $null }
    Start-EasyCliDaemon
    $cwd = (Get-Location).Path
    try {
        $json = & $bin @(
            'query',
            "--buffer=$Buffer",
            "--cursor=$Cursor",
            "--cwd=$cwd"
        ) 2>$null
        if (-not $json) { return $null }
        return $json | ConvertFrom-Json
    } catch {
        return $null
    }
}

function Clear-EasyCliMenu {
    if ($script:EasyCliPaintedLines -gt 0) {
        try {
            $pos = [Console]::GetCursorPosition()
            $width = [Math]::Max(1, [Console]::WindowWidth - 1)
            for ($i = 1; $i -le $script:EasyCliPaintedLines; $i++) {
                $row = $pos.Item2 + $i
                if ($row -ge [Console]::WindowHeight) { break }
                [Console]::SetCursorPosition(0, $row)
                [Console]::Write((' ' * $width))
            }
            [Console]::SetCursorPosition($pos.Item1, $pos.Item2)
        } catch { }
        $script:EasyCliPaintedLines = 0
    }
    $script:EasyCliMenuOpen = $false
    $script:EasyCliItems = @()
}

function Write-EasyCliMenu {
    if (-not $script:EasyCliMenuOpen -or $script:EasyCliItems.Count -eq 0) { return }

    $total = $script:EasyCliItems.Count
    $max = [Math]::Min($script:EasyCliMaxLines, $total)
    $first = 0
    if ($script:EasyCliSelected -ge $max) {
        $first = $script:EasyCliSelected - $max + 1
    }
    $last = [Math]::Min($first + $max, $total) - 1

    $pad = 0
    for ($i = $first; $i -le $last; $i++) {
        $lab = [string]$script:EasyCliItems[$i].label
        if ($lab.Length -gt $pad) { $pad = $lab.Length }
    }

    $width = [Math]::Max(20, [Console]::WindowWidth - 1)
    $lines = New-Object System.Collections.Generic.List[string]
    for ($i = $first; $i -le $last; $i++) {
        $it = $script:EasyCliItems[$i]
        $mark = if ($i -eq $script:EasyCliSelected) { '> ' } else { '  ' }
        $lab = ([string]$it.label).PadRight($pad)
        $desc = if ($it.description) { [string]$it.description } else { '' }
        $row = if ($desc) { "$mark$lab  $desc" } else { "$mark$lab" }
        if ($row.Length -gt $width) { $row = $row.Substring(0, $width) }
        $lines.Add($row)
    }
    $footer = "  $($script:EasyCliSelected + 1)/$total · Up/Down Tab Esc"
    if ($footer.Length -gt $width) { $footer = $footer.Substring(0, $width) }
    $lines.Add($footer)

    # Clear previous paint if the new menu is shorter.
    if ($script:EasyCliPaintedLines -gt $lines.Count) {
        try {
            $pos = [Console]::GetCursorPosition()
            for ($i = $lines.Count + 1; $i -le $script:EasyCliPaintedLines; $i++) {
                $row = $pos.Item2 + $i
                if ($row -ge [Console]::WindowHeight) { break }
                [Console]::SetCursorPosition(0, $row)
                [Console]::Write((' ' * $width))
            }
            [Console]::SetCursorPosition($pos.Item1, $pos.Item2)
        } catch { }
    }

    try {
        $pos = [Console]::GetCursorPosition()
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $row = $pos.Item2 + 1 + $i
            if ($row -ge [Console]::WindowHeight) { break }
            [Console]::SetCursorPosition(0, $row)
            [Console]::Write($lines[$i].PadRight($width))
        }
        [Console]::SetCursorPosition($pos.Item1, $pos.Item2)
        $script:EasyCliPaintedLines = $lines.Count
    } catch { }
}

function Show-EasyCliMenu {
    param([object]$Response)
    if (-not $Response -or -not $Response.items -or $Response.items.Count -eq 0) {
        Clear-EasyCliMenu
        return
    }
    $script:EasyCliItems = @($Response.items)
    $script:EasyCliSelected = 0
    if ($Response.replace) {
        $script:EasyCliReplaceStart = [int]$Response.replace.start
        $script:EasyCliReplaceEnd = [int]$Response.replace.end
    } else {
        $script:EasyCliReplaceStart = 0
        $script:EasyCliReplaceEnd = 0
    }
    $script:EasyCliMenuOpen = $true
    Write-EasyCliMenu
}

function Request-EasyCliRefresh {
    $buffer = $null
    $cursor = $null
    [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$buffer, [ref]$cursor)
    if ([string]::IsNullOrEmpty($buffer)) {
        Clear-EasyCliMenu
        return
    }
    $resp = Invoke-EasyCliQuery -Buffer $buffer -Cursor $cursor
    if ($resp -and $resp.items -and $resp.items.Count -gt 0) {
        Show-EasyCliMenu -Response $resp
    } else {
        Clear-EasyCliMenu
    }
}

function Insert-EasyCliSelection {
    if (-not $script:EasyCliMenuOpen -or $script:EasyCliItems.Count -eq 0) { return $false }
    $insert = [string]$script:EasyCliItems[$script:EasyCliSelected].insert
    $buffer = $null
    $cursor = $null
    [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$buffer, [ref]$cursor)
    $start = $script:EasyCliReplaceStart
    $end = $script:EasyCliReplaceEnd
    if ($end -gt $buffer.Length) { $end = $buffer.Length }
    if ($start -gt $end) { $start = $end }
    if ($start -lt 0) { $start = 0 }
    $length = $end - $start
    Clear-EasyCliMenu
    [Microsoft.PowerShell.PSConsoleReadLine]::Replace($start, $length, $insert)
    Request-EasyCliRefresh
    return $true
}

function Enable-EasyCLI {
    if ($script:EasyCliEnabled) { return }
    Import-Module PSReadLine -ErrorAction SilentlyContinue
    if (-not (Get-Module PSReadLine)) {
        Write-Warning 'EasyCLI requires PSReadLine (PowerShell 7+).'
        return
    }
    $bin = Get-EasyCliBinary
    if (-not $bin) {
        Write-Warning 'easycli binary not found. Set EASYCLI_BIN or run install.ps1.'
        return
    }
    $script:EasyCliBin = $bin
    $script:EasyCliEnabled = $true
    Start-EasyCliDaemon

    Set-PSReadLineKeyHandler -Key SelfInsert -BriefDescription 'EasyCli self-insert' -ScriptBlock {
        param($key, $arg)
        [Microsoft.PowerShell.PSConsoleReadLine]::SelfInsert($key, $arg)
        Request-EasyCliRefresh
    }

    Set-PSReadLineKeyHandler -Key Backspace,Ctrl+h -BriefDescription 'EasyCli backspace' -ScriptBlock {
        param($key, $arg)
        [Microsoft.PowerShell.PSConsoleReadLine]::BackwardDeleteChar($key, $arg)
        Request-EasyCliRefresh
    }

    Set-PSReadLineKeyHandler -Key Delete -BriefDescription 'EasyCli delete' -ScriptBlock {
        param($key, $arg)
        [Microsoft.PowerShell.PSConsoleReadLine]::DeleteChar($key, $arg)
        Request-EasyCliRefresh
    }

    Set-PSReadLineKeyHandler -Key Tab -BriefDescription 'EasyCli tab' -ScriptBlock {
        param($key, $arg)
        if ($script:EasyCliMenuOpen -and $script:EasyCliItems.Count -gt 0) {
            [void](Insert-EasyCliSelection)
            return
        }
        [Microsoft.PowerShell.PSConsoleReadLine]::TabCompleteNext($key, $arg)
    }

    Set-PSReadLineKeyHandler -Key UpArrow -BriefDescription 'EasyCli up' -ScriptBlock {
        param($key, $arg)
        if ($script:EasyCliMenuOpen -and $script:EasyCliItems.Count -gt 0) {
            if ($script:EasyCliSelected -le 0) {
                Clear-EasyCliMenu
                [Microsoft.PowerShell.PSConsoleReadLine]::PreviousHistory($key, $arg)
                return
            }
            $script:EasyCliSelected--
            Write-EasyCliMenu
            return
        }
        [Microsoft.PowerShell.PSConsoleReadLine]::PreviousHistory($key, $arg)
    }

    Set-PSReadLineKeyHandler -Key DownArrow -BriefDescription 'EasyCli down' -ScriptBlock {
        param($key, $arg)
        if ($script:EasyCliMenuOpen -and $script:EasyCliItems.Count -gt 0) {
            if ($script:EasyCliSelected -lt $script:EasyCliItems.Count - 1) {
                $script:EasyCliSelected++
                Write-EasyCliMenu
            }
            return
        }
        [Microsoft.PowerShell.PSConsoleReadLine]::NextHistory($key, $arg)
    }

    Set-PSReadLineKeyHandler -Key Escape -BriefDescription 'EasyCli escape' -ScriptBlock {
        param($key, $arg)
        if ($script:EasyCliMenuOpen) {
            Clear-EasyCliMenu
            return
        }
        [Microsoft.PowerShell.PSConsoleReadLine]::RevertLine()
    }

    Set-PSReadLineKeyHandler -Key Enter -BriefDescription 'EasyCli enter' -ScriptBlock {
        param($key, $arg)
        Clear-EasyCliMenu
        [Microsoft.PowerShell.PSConsoleReadLine]::AcceptLine($key, $arg)
    }

    Set-PSReadLineKeyHandler -Key Ctrl+c -BriefDescription 'EasyCli cancel' -ScriptBlock {
        param($key, $arg)
        Clear-EasyCliMenu
        [Microsoft.PowerShell.PSConsoleReadLine]::CancelLine($key, $arg)
    }
}

function Disable-EasyCLI {
    Clear-EasyCliMenu
    $script:EasyCliEnabled = $false
    Write-Host 'EasyCLI disabled for this session. Open a new shell to restore default key bindings.'
}

if (-not $env:EASYCLI_DISABLE_AUTO) {
    Enable-EasyCLI
}

Export-ModuleMember -Function Enable-EasyCLI, Disable-EasyCLI
