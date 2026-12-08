# install.ps1 — Windows install for EasyCLI (engine + specs)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$Prefix = if ($env:PREFIX) { $env:PREFIX } else { Join-Path $env:USERPROFILE ".local" }
$BinDir = Join-Path $Prefix "bin"
$ShareDir = Join-Path $Prefix "share\easycli"

New-Item -ItemType Directory -Force -Path $BinDir, $ShareDir | Out-Null

Push-Location $Root
cargo build --release -p cli-autocomplete
Pop-Location

Copy-Item (Join-Path $Root "target\release\easycli.exe") (Join-Path $BinDir "easycli.exe") -Force
# Optional: set CLI_AC_SPECS_DIR to a folder of JSON override specs.
Copy-Item (Join-Path $Root "zsh\easycli.zsh") (Join-Path $ShareDir "easycli.zsh") -Force

Write-Host "Installed to $BinDir\easycli.exe"
Write-Host "Use from Git Bash/WSL zsh with CLI_AC_BIN set to that path."
Write-Host "Run: easycli doctor"