# install.ps1 — Windows install for cli-autocomplete (engine + specs)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$Prefix = if ($env:PREFIX) { $env:PREFIX } else { Join-Path $env:USERPROFILE ".local" }
$BinDir = Join-Path $Prefix "bin"
$ShareDir = Join-Path $Prefix "share\cli-autocomplete"

New-Item -ItemType Directory -Force -Path $BinDir, $ShareDir | Out-Null

Push-Location $Root
cargo build --release -p cli-autocomplete
Pop-Location

Copy-Item (Join-Path $Root "target\release\cli-autocomplete.exe") (Join-Path $BinDir "cli-autocomplete.exe") -Force
# Optional: set CLI_AC_SPECS_DIR to a folder of JSON override specs.
Copy-Item (Join-Path $Root "zsh\cli-autocomplete.zsh") (Join-Path $ShareDir "cli-autocomplete.zsh") -Force

Write-Host "Installed to $BinDir\cli-autocomplete.exe"
Write-Host "Use from Git Bash/WSL zsh with CLI_AC_BIN set to that path."
Write-Host "Run: cli-autocomplete doctor"
