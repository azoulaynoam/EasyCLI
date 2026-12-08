#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PREFIX="${PREFIX:-$HOME/.local}"
BIN_DIR="$PREFIX/bin"
SHARE_DIR="$PREFIX/share/easycli"

mkdir -p "$BIN_DIR" "$SHARE_DIR"

echo "Building easycli..."
(
  cd "$ROOT"
  source "${HOME}/.cargo/env" 2>/dev/null || true
  cargo build --release -p easycli
)

cp "$ROOT/target/release/easycli" "$BIN_DIR/easycli"
chmod +x "$BIN_DIR/easycli"
# A daemon started from the previous binary would keep answering with the old
# code. Stop it; the plugin starts the new one at the next prompt.
pkill -f "easycli daemon" 2>/dev/null || true
# Optional JSON overrides: export EASYCLI_SPECS_DIR="$SHARE_DIR/specs" and add *.json there.
cp "$ROOT/zsh/easycli.zsh" "$SHARE_DIR/easycli.zsh"

export EASYCLI_BIN="$BIN_DIR/easycli"
export PATH="$BIN_DIR:$PATH"

PLUGIN="$SHARE_DIR/easycli.zsh"
"$BIN_DIR/easycli" install --plugin "$PLUGIN"

CFG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/easycli"
mkdir -p "$CFG_DIR"
VERSION="$(awk '/^\[workspace\.package\]/{p=1;next} p&&/^version/{gsub(/.*"|".*/,"");print;exit}' "$ROOT/Cargo.toml")"
COMMIT="$(cd "$ROOT" && git rev-parse HEAD 2>/dev/null || true)"
{
  echo "EASYCLI_SOURCE_ROOT=$ROOT"
  echo "EASYCLI_REPO=https://github.com/azoulaynoam/EasyCLI.git"
  echo "EASYCLI_BRANCH=main"
  echo "EASYCLI_REMOTE_RAW=https://raw.githubusercontent.com/azoulaynoam/EasyCLI/main"
  echo "EASYCLI_PLUGIN=$PLUGIN"
  echo "EASYCLI_BIN=$BIN_DIR/easycli"
  echo "EASYCLI_INSTALLED_VERSION=${VERSION:-unknown}"
  echo "EASYCLI_INSTALLED_COMMIT=${COMMIT:-}"
} > "$CFG_DIR/install.env"

if [[ "$(uname -s)" == Darwin ]] && command -v swift &>/dev/null; then
  echo "Building macOS menu bar helper..."
  if "$ROOT/macos/build-menubar.sh"; then
    MENUBAR_APP="$ROOT/macos/EasyCLIMenubar.app"
    APP_DEST="$HOME/Applications/EasyCLI.app"
    mkdir -p "$HOME/Applications"
  # Quit the old helper so macOS does not keep running a replaced bundle.
    pkill -x EasyCLIMenubar 2>/dev/null || true
    rm -rf "$APP_DEST"
    cp -R "$MENUBAR_APP" "$APP_DEST"
    open "$APP_DEST" 2>/dev/null || true
    echo "Menu bar app: $APP_DEST"
    echo "Open it once (or add Login Items) for the top-bar toggle."
  else
    echo "Menu bar build skipped (see errors above)."
  fi
fi

echo ""
echo "Installed to $BIN_DIR/easycli"
echo "Ensure $BIN_DIR is on your PATH, then restart zsh or: source ~/.zshrc"
echo "Run: easycli doctor"