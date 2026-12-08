# CLI AutoComplete — PowerShell adapter (Windows / pwsh on any OS)
# Same Rust engine as the zsh plugin. In-console menu under the prompt.

$script:CliAcBin = if ($env:CLI_AC_BIN) { $env:CLI_AC_BIN } else { 'cli-autocomplete' }
$script:CliAcMaxLines = if ($env:CLI_AC_MAX_LINES) { [int]$env:CLI_AC_MAX_LINES } else { 8 }
$script:CliAcEnabled = $false
$script:CliAcMenuOpen = $false
$script:CliAcSelected = 0
$script:CliAcItems = @()
$script:CliAcReplaceStart = 0
$script:CliAcReplaceEnd = 0
$script:CliAcPaintedLines = 0
$script:CliAcDaemonStarted = $false

function Get-CliAcBinary {
    if (Get-Command -Name $script:CliAcBin -ErrorAction SilentlyContinue) {
        return (Get-Command $script:CliAcBin).Source
    }
    $candidates = @(
        (Join-Path $env:USERPROFILE '.local\bin\cli-autocomplete.exe'),
        (Join-Path $env:USERPROFILE '.local\bin\cli-autocomplete'),
        (Join-Path $env:LOCALAPPDATA 'cli-autocomplete\bin\cli-autocomplete.exe'),
        (Join-Path $PSScriptRoot '..\..\target\release\cli-autocomplete.exe'),
        (Join-Path $PSScriptRoot '..\..\target\release\cli-autocomplete')
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return $null
}

function Start-CliAcDaemon {
    if ($env:CLI_AC_NO_DAEMON) { return }
    if ($script:CliAcDaemonStarted) { return }
    $bin = Get-CliAcBinary
    if (-not $bin) { return }
    try {
        Start-Process -FilePath $bin -ArgumentList 'daemon' -WindowStyle Hidden -ErrorAction SilentlyContinue | Out-Null
        $script:CliAcDaemonStarted = $true
    } catch { }
}

function Invoke-CliAcQuery {
    param([string]$Buffer, [int]$Cursor)
    $bin = Get-CliAcBinary
    if (-not $bin) { return $null }
    Start-CliAcDaemon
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

function Clear-CliAcMenu {
    if ($script:CliAcPaintedLines -gt 0) {
        try {
            $pos = [Console]::GetCursorPosition()
            $width = [Math]::Max(1, [Console]::WindowWidth - 1)
            for ($i = 1; $i -le $script:CliAcPaintedLines; $i++) {
                $row = $pos.Item2 + $i
                if ($row -ge [Console]::WindowHeight) { break }
                [Console]::SetCursorPosition(0, $row)
                [Console]::Write((' ' * $width))
            }
            [Console]::SetCursorPosition($pos.Item1, $pos.Item2)
        } catch { }
        $script:CliAcPaintedLines = 0
    }
    $script:CliAcMenuOpen = $false
    $script:CliAcItems = @()
}

function Write-CliAcMenu {
    if (-not $script:CliAcMenuOpen -or $script:CliAcItems.Count -eq 0) { return }

    $total = $script:CliAcItems.Count
    $max = [Math]::Min($script:CliAcMaxLines, $total)
    $first = 0
    if ($script:CliAcSelected -ge $max) {
        $first = $script:CliAcSelected - $max + 1
    }
    $last = [Math]::Min($first + $max, $total) - 1

    $pad = 0
    for ($i = $first; $i -le $last; $i++) {
        $lab = [string]$script:CliAcItems[$i].label
        if ($lab.Length -gt $pad) { $pad = $lab.Length }
    }

    $width = [Math]::Max(20, [Console]::WindowWidth - 1)
    $lines = New-Object System.Collections.Generic.List[string]
    for ($i = $first; $i -le $last; $i++) {
        $it = $script:CliAcItems[$i]
        $mark = if ($i -eq $script:CliAcSelected) { '> ' } else { '  ' }
        $lab = ([string]$it.label).PadRight($pad)
        $desc = if ($it.description) { [string]$it.description } else { '' }
        $row = if ($desc) { "$mark$lab  $desc" } else { "$mark$lab" }
        if ($row.Length -gt $width) { $row = $row.Substring(0, $width) }
        $lines.Add($row)
    }
    $footer = "  $($script:CliAcSelected + 1)/$total · Up/Down Tab Esc"
    if ($footer.Length -gt $width) { $footer = $footer.Substring(0, $width) }
    $lines.Add($footer)

    # Clear previous paint if the new menu is shorter.
    if ($script:CliAcPaintedLines -gt $lines.Count) {
        try {
            $pos = [Console]::GetCursorPosition()
            for ($i = $lines.Count + 1; $i -le $script:CliAcPaintedLines; $i++) {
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
        $script:CliAcPaintedLines = $lines.Count
    } catch { }
}

function Show-CliAcMenu {
    param([object]$Response)
    if (-not $Response -or -not $Response.items -or $Response.items.Count -eq 0) {
        Clear-CliAcMenu
        return
    }
    $script:CliAcItems = @($Response.items)
    $script:CliAcSelected = 0
    if ($Response.replace) {
        $script:CliAcReplaceStart = [int]$Response.replace.start
        $script:CliAcReplaceEnd = [int]$Response.replace.end
    } else {
        $script:CliAcReplaceStart = 0
        $script:CliAcReplaceEnd = 0
    }
    $script:CliAcMenuOpen = $true
    Write-CliAcMenu
}

function Request-CliAcRefresh {
    $buffer = $null
    $cursor = $null
    [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$buffer, [ref]$cursor)
    if ([string]::IsNullOrEmpty($buffer)) {
        Clear-CliAcMenu
        return
    }
    $resp = Invoke-CliAcQuery -Buffer $buffer -Cursor $cursor
    if ($resp -and $resp.items -and $resp.items.Count -gt 0) {
        Show-CliAcMenu -Response $resp
    } else {
        Clear-CliAcMenu
    }
}

function Insert-CliAcSelection {
    if (-not $script:CliAcMenuOpen -or $script:CliAcItems.Count -eq 0) { return $false }
    $insert = [string]$script:CliAcItems[$script:CliAcSelected].insert
    $buffer = $null
    $cursor = $null
    [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$buffer, [ref]$cursor)
    $start = $script:CliAcReplaceStart
    $end = $script:CliAcReplaceEnd
    if ($end -gt $buffer.Length) { $end = $buffer.Length }
    if ($start -gt $end) { $start = $end }
    if ($start -lt 0) { $start = 0 }
    $length = $end - $start
    Clear-CliAcMenu
    [Microsoft.PowerShell.PSConsoleReadLine]::Replace($start, $length, $insert)
    return $true
}

function Enable-CliAutocomplete {
    if ($script:CliAcEnabled) { return }
    Import-Module PSReadLine -ErrorAction SilentlyContinue
    if (-not (Get-Module PSReadLine)) {
        Write-Warning 'CliAutocomplete requires PSReadLine (PowerShell 7+).'
        return
    }
    $bin = Get-CliAcBinary
    if (-not $bin) {
        Write-Warning 'cli-autocomplete binary not found. Set CLI_AC_BIN or run install.ps1.'
        return
    }
    $script:CliAcBin = $bin
    $script:CliAcEnabled = $true
    Start-CliAcDaemon

    Set-PSReadLineKeyHandler -Key SelfInsert -BriefDescription 'CliAc self-insert' -ScriptBlock {
        param($key, $arg)
        [Microsoft.PowerShell.PSConsoleReadLine]::SelfInsert($key, $arg)
        Request-CliAcRefresh
    }

    Set-PSReadLineKeyHandler -Key Backspace,Ctrl+h -BriefDescription 'CliAc backspace' -ScriptBlock {
        param($key, $arg)
        [Microsoft.PowerShell.PSConsoleReadLine]::BackwardDeleteChar($key, $arg)
        Request-CliAcRefresh
    }

    Set-PSReadLineKeyHandler -Key Delete -BriefDescription 'CliAc delete' -ScriptBlock {
        param($key, $arg)
        [Microsoft.PowerShell.PSConsoleReadLine]::DeleteChar($key, $arg)
        Request-CliAcRefresh
    }

    Set-PSReadLineKeyHandler -Key Tab -BriefDescription 'CliAc tab' -ScriptBlock {
        param($key, $arg)
        if ($script:CliAcMenuOpen -and $script:CliAcItems.Count -gt 0) {
            [void](Insert-CliAcSelection)
            return
        }
        [Microsoft.PowerShell.PSConsoleReadLine]::TabCompleteNext($key, $arg)
    }

    Set-PSReadLineKeyHandler -Key UpArrow -BriefDescription 'CliAc up' -ScriptBlock {
        param($key, $arg)
        if ($script:CliAcMenuOpen -and $script:CliAcItems.Count -gt 0) {
            if ($script:CliAcSelected -le 0) {
                Clear-CliAcMenu
                [Microsoft.PowerShell.PSConsoleReadLine]::PreviousHistory($key, $arg)
                return
            }
            $script:CliAcSelected--
            Write-CliAcMenu
            return
        }
        [Microsoft.PowerShell.PSConsoleReadLine]::PreviousHistory($key, $arg)
    }

    Set-PSReadLineKeyHandler -Key DownArrow -BriefDescription 'CliAc down' -ScriptBlock {
        param($key, $arg)
        if ($script:CliAcMenuOpen -and $script:CliAcItems.Count -gt 0) {
            if ($script:CliAcSelected -lt $script:CliAcItems.Count - 1) {
                $script:CliAcSelected++
                Write-CliAcMenu
            }
            return
        }
        [Microsoft.PowerShell.PSConsoleReadLine]::NextHistory($key, $arg)
    }

    Set-PSReadLineKeyHandler -Key Escape -BriefDescription 'CliAc escape' -ScriptBlock {
        param($key, $arg)
        if ($script:CliAcMenuOpen) {
            Clear-CliAcMenu
            return
        }
        [Microsoft.PowerShell.PSConsoleReadLine]::RevertLine()
    }

    Set-PSReadLineKeyHandler -Key Enter -BriefDescription 'CliAc enter' -ScriptBlock {
        param($key, $arg)
        Clear-CliAcMenu
        [Microsoft.PowerShell.PSConsoleReadLine]::AcceptLine($key, $arg)
    }

    Set-PSReadLineKeyHandler -Key Ctrl+c -BriefDescription 'CliAc cancel' -ScriptBlock {
        param($key, $arg)
        Clear-CliAcMenu
        [Microsoft.PowerShell.PSConsoleReadLine]::CancelLine($key, $arg)
    }
}

function Disable-CliAutocomplete {
    Clear-CliAcMenu
    $script:CliAcEnabled = $false
    Write-Host 'CliAutocomplete disabled for this session. Open a new shell to restore default key bindings.'
}

if (-not $env:CLI_AC_DISABLE_AUTO) {
    Enable-CliAutocomplete
}

Export-ModuleMember -Function Enable-CliAutocomplete, Disable-CliAutocomplete
