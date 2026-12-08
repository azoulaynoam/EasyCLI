# CLI AutoComplete

In-terminal CLI autocomplete for **zsh** (MVP). Suggests commands, subcommands, options, and paths with short descriptions as you type—similar to Kiro/Fig-style menus, rendered inside the terminal.

## Features

- Commands from `$PATH`
- Subcommands and flags by running the real binary and parsing `--help` (cached in the daemon)
- `npm run` / `make` targets from `package.json` and `Makefile` in the current directory
- Optional JSON overrides via `CLI_AC_SPECS_DIR` (not required)
- File and directory completion
- `git checkout` / `git switch` branch names (via `git branch`)
- Background **daemon** (Unix socket / Windows TCP) caches `--help` output and `$PATH`; if it is not running the engine still completes in-process
- Cross-platform **engine** (Rust); zsh plugin today, same protocol for future shells

## Install

### Homebrew (macOS / Linux)

```bash
brew tap azoulaynoam/easycli
brew install cli-autocomplete
cli-autocomplete install --plugin "$(brew --prefix)/share/cli-autocomplete/cli-autocomplete.zsh"
```

Restart zsh or `source ~/.zshrc`.

### From source

```bash
./install/install.sh
```

Or manually:

```bash
cargo build --release -p cli-autocomplete
export CLI_AC_BIN="$(pwd)/target/release/cli-autocomplete"
cli-autocomplete install --plugin "$(pwd)/zsh/cli-autocomplete.zsh"
```

Add `~/.local/bin` to `PATH` if you used the install script defaults.

## Usage

Start a new zsh session. Type e.g. `gi`, `git `, `git checkout `, or `ls ~/`.

| Key | Action |
|-----|--------|
| ↑ / ↓ | Change selection while the menu is open; otherwise command history as usual. ↑ on the first row closes the menu and goes to history |
| Tab | Insert selected suggestion; zsh's normal completion when the menu is closed |
| Esc | Dismiss menu |
| Enter | Run the line as typed (the selection is not inserted) |

The menu closes on its own when the line changes in any other way: moving the cursor, pasting, killing text, or recalling history.

## macOS menu bar (optional)

After `./install/install.sh` on macOS (with Xcode Command Line Tools / `swift`), a **CLI AutoComplete** icon appears in the menu bar when you open **Applications → CLI AutoComplete**.

- Click the icon → **Terminal autocomplete** switch to turn suggestions on or off for all zsh sessions.
- State is stored in `~/.local/state/cli-autocomplete/enabled` (same as `cli-autocomplete enable|disable|toggle`).

## Commands

```bash
cli-autocomplete daemon    # background IPC server
cli-autocomplete doctor    # diagnostics
cli-autocomplete enable    # turn on (CLI / scripts)
cli-autocomplete disable   # turn off
cli-autocomplete toggle
cli-autocomplete status    # enabled | disabled
cli-autocomplete query --buffer "git che" --cursor 7
cli-autocomplete complete --buffer "git " --cursor 4
```

## Environment

| Variable | Default |
|----------|---------|
| `CLI_AC_BIN` | `cli-autocomplete` |
| `CLI_AC_MAX_LINES` | `8` |
| `CLI_AC_NO_DAEMON` | unset (set to skip daemon) |

Requires `python3` or `jq` in zsh for JSON parsing.

## Windows

Build the same binary with `cargo build --release` (e.g. Git Bash or MSVC toolchain). Use zsh in WSL or Git Bash with this plugin; PowerShell adapter is planned later.

## License

MIT
