#!/usr/bin/env bash
# Build release binaries for common targets (requires rustup targets).
set -euo pipefail
cd "$(dirname "$0")/.."
source "${HOME}/.cargo/env" 2>/dev/null || true

TARGETS=(
  aarch64-apple-darwin
  x86_64-apple-darwin
  x86_64-unknown-linux-gnu
  x86_64-pc-windows-gnu
)

mkdir -p dist

for t in "${TARGETS[@]}"; do
  echo "== $t =="
  rustup target add "$t" 2>/dev/null || true
  cargo build --release -p cli-autocomplete --target "$t"
  ext=""
  [[ "$t" == *windows* ]] && ext=".exe"
  out="dist/cli-autocomplete-${t}${ext}"
  cp "target/${t}/release/cli-autocomplete${ext}" "$out"
  echo "  -> $out"
done

echo "Copy specs into dist:"
cp -R specs/bundled dist/specs-bundled
echo "Done."
