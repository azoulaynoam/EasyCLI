# EasyCLI

**EasyCLI** is in-terminal autocomplete for **zsh** (MVP). Suggests commands, subcommands, options, and paths with short descriptions as you type—similar to Kiro/Fig-style menus, rendered inside the terminal.

## Features

- Commands from `$PATH`
- Subcommands and flags by running the real binary and parsing `--help` (cached in the daemon)
- Bundled specs for **npm**, **pip**, **composer**, **cargo**, **git**, **docker**, **kubectl**
- `npm run` / `composer run-script` scripts from `package.json` and `composer.json`
- `make` targets from `Makefile` in the current directory
- Optional JSON overrides via `EASYCLI_SPECS_DIR` (not required)
- File and directory completion
- `git checkout` / `git switch` branch names (via `git branch`)
- Background **daemon** (Unix socket / Windows TCP) caches `--help` output and `$PATH`; if it is not running the engine still completes in-process
- Cross-platform **engine** (Rust); zsh plugin today, same protocol for future shells

## Install

### Homebrew (macOS / Linux)

```bash
brew tap azoulaynoam/easycli
brew install easycli
easycli install --plugin "$(brew --prefix)/share/easycli/easycli.zsh"
```

Restart zsh or `source ~/.zshrc`.

If you previously installed from source, remove `~/.local/bin/cli-autocomplete` so Homebrew’s `easycli` is not shadowed on `PATH` (or set `EASYCLI_BIN` to the binary you want).

### From source

```bash
./install/install.sh
```

Or manually:

```bash
cargo build --release -p easycli
export EASYCLI_BIN="$(pwd)/target/release/easycli"
easycli install --plugin "$(pwd)/zsh/easycli.zsh"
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

After `./install/install.sh` on macOS (with Xcode Command Line Tools / `swift`), an **EasyCLI** icon appears in the menu bar when you open **Applications → EasyCLI**.

- Click the icon → **Terminal autocomplete** switch to turn suggestions on or off for all zsh sessions.
- **Open at login** adds EasyCLI to your Login Items (macOS 13+).
- State is stored in `~/.local/state/easycli/enabled` (same as `easycli enable|disable|toggle`).
- **Check for updates** / **Update from GitHub** pulls [azoulaynoam/EasyCLI](https://github.com/azoulaynoam/EasyCLI) and re-runs `install/install.sh` (same as `easycli update --detach`).

## Commands

```bash
easycli daemon    # background IPC server
easycli doctor    # diagnostics
easycli enable    # turn on (CLI / scripts)
easycli disable   # turn off
easycli toggle
easycli status    # enabled | disabled
easycli update-check       # compare with github.com/azoulaynoam/EasyCLI
easycli update-check --json
easycli update             # git pull + ./install/install.sh
easycli query --buffer "git che" --cursor 7
easycli complete --buffer "git " --cursor 4
```

## Environment

| Variable | Default |
|----------|---------|
| `EASYCLI_BIN` | `easycli` |
| `EASYCLI_MAX_LINES` | `8` |
| `EASYCLI_NO_DAEMON` | unset (set to skip daemon) |

Requires `python3` or `jq` in zsh for JSON parsing.

## Windows

Build the same binary with `cargo build --release` (e.g. Git Bash or MSVC toolchain). Use zsh in WSL or Git Bash with this plugin; PowerShell adapter is planned later.

## License

MIT