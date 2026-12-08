#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PREFIX="${PREFIX:-$HOME/.local}"
BIN_DIR="$PREFIX/bin"
SHARE_DIR="$PREFIX/share/cli-autocomplete"

mkdir -p "$BIN_DIR" "$SHARE_DIR"

echo "Building cli-autocomplete..."
(
  cd "$ROOT"
  source "${HOME}/.cargo/env" 2>/dev/null || true
  cargo build --release -p cli-autocomplete
)

cp "$ROOT/target/release/cli-autocomplete" "$BIN_DIR/cli-autocomplete"
chmod +x "$BIN_DIR/cli-autocomplete"
# A daemon started from the previous binary would keep answering with the old
# code. Stop it; the plugin starts the new one at the next prompt.
pkill -f "cli-autocomplete daemon" 2>/dev/null || true
# Optional JSON overrides: export CLI_AC_SPECS_DIR="$SHARE_DIR/specs" and add *.json there.
cp "$ROOT/zsh/cli-autocomplete.zsh" "$SHARE_DIR/cli-autocomplete.zsh"

export CLI_AC_BIN="$BIN_DIR/cli-autocomplete"
export PATH="$BIN_DIR:$PATH"

PLUGIN="$SHARE_DIR/cli-autocomplete.zsh"
"$BIN_DIR/cli-autocomplete" install --plugin "$PLUGIN"

if [[ "$(uname -s)" == Darwin ]] && command -v swift &>/dev/null; then
  echo "Building macOS menu bar helper..."
  if "$ROOT/macos/build-menubar.sh"; then
    MENUBAR_APP="$ROOT/macos/CLIAutocompleteMenubar.app"
    APP_DEST="$HOME/Applications/CLI AutoComplete.app"
    mkdir -p "$HOME/Applications"
    rm -rf "$APP_DEST"
    cp -R "$MENUBAR_APP" "$APP_DEST"
    echo "Menu bar app: $APP_DEST"
    echo "Open it once (or add Login Items) for the top-bar toggle."
  else
    echo "Menu bar build skipped (see errors above)."
  fi
fi

echo ""
echo "Installed to $BIN_DIR/cli-autocomplete"
echo "Ensure $BIN_DIR is on your PATH, then restart zsh or: source ~/.zshrc"
echo "Run: cli-autocomplete doctor"
