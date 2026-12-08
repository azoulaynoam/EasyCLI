#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/macos/CLIAutocompleteMenubar"
APP="$ROOT/macos/CLIAutocompleteMenubar.app"

if [[ "$(uname -s)" != Darwin ]]; then
  echo "Menu bar app is macOS only." >&2
  exit 1
fi

cd "$SRC"
swift build -c release

mkdir -p "$APP/Contents/MacOS"
cp "$SRC/.build/release/CLIAutocompleteMenubar" "$APP/Contents/MacOS/"
cp "$SRC/Info.plist" "$APP/Contents/Info.plist"

echo "Built $APP"