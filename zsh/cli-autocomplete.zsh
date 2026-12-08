# CLI In-Terminal Autocomplete — zsh plugin
#
# Shows a suggestion menu under the prompt while you type. Suggestions come
# from the `cli-autocomplete` engine; this file only handles keys and drawing.

: "${CLI_AC_BIN:=cli-autocomplete}"
: "${CLI_AC_MAX_LINES:=8}"
: "${CLI_AC_STATE_DIR:=${XDG_STATE_HOME:-$HOME/.local/state}/cli-autocomplete}"

typeset -g CLI_AC_MENU_OPEN=0
typeset -g CLI_AC_PAINTED=0
typeset -g CLI_AC_SELECTED=1
typeset -g -a CLI_AC_LABELS=()
typeset -g -a CLI_AC_DESCS=()
typeset -g -a CLI_AC_INSERTS=()
typeset -g CLI_AC_REPLACE_START=0
typeset -g CLI_AC_REPLACE_END=0
# Buffer and cursor the open menu was computed for. The menu only acts on
# keys while the line still matches; any other edit makes it stale.
typeset -g CLI_AC_MENU_KEY=""
typeset -g CLI_AC_SOCKET="${CLI_AC_STATE_DIR}/engine.sock"
# Widgets the keys we take over were bound to before, by key sequence.
typeset -gA CLI_AC_ORIG_KEYS
# Shared with the macOS menu bar app (~/.local/state/cli-autocomplete/enabled).
_cli_ac_enabled() {
  [[ -n "${CLI_AC_DISABLE:-}" ]] && return 1
  local f="${CLI_AC_STATE_DIR}/enabled" val
  [[ -f "$f" ]] || return 0
  val=$(<"$f")
  val="${val//[$'\t\r\n ']/}"
  [[ "$val" != "0" && "$val" != [Ff][Aa][Ll][Ss][Ee] ]]
}

# --- daemon -----------------------------------------------------------------
# The daemon only makes lookups faster (it keeps specs and $PATH cached).
# Without it the engine answers each query in-process.

_cli_ac_daemon_alive() {
  [[ -S "$CLI_AC_SOCKET" ]] || return 1
  # The socket file outlives a daemon that was killed or lost to a reboot,
  # so its presence proves nothing: connect to find out.
  zmodload zsh/net/socket 2>/dev/null || return 0
  local REPLY
  zsocket "$CLI_AC_SOCKET" 2>/dev/null || return 1
  exec {REPLY}>&-
  return 0
}

_cli_ac_ensure_daemon() {
  [[ -n "${CLI_AC_NO_DAEMON:-}" ]] && return 0
  _cli_ac_daemon_alive && return 0
  command -v "$CLI_AC_BIN" &>/dev/null || return 0
  command mkdir -p "$CLI_AC_STATE_DIR" 2>/dev/null || return 0
  command "$CLI_AC_BIN" daemon </dev/null &>/dev/null &!
}

# --- engine query -----------------------------------------------------------

_cli_ac_parse_response() {
  local resp="$1"
  CLI_AC_LABELS=()
  CLI_AC_DESCS=()
  CLI_AC_INSERTS=()
  CLI_AC_SELECTED=1

  if command -v python3 &>/dev/null; then
    local -a lines
    lines=("${(@f)$(command python3 - <<'PY' "$resp"
import json,sys
d=json.loads(sys.argv[1])
r=d.get("replace") or {}
print(f"{r.get('start',0)}\t{r.get('end',0)}")
for it in d.get("items",[]):
    ins=it.get("insert","")
    lab=it.get("label",ins)
    des=it.get("description") or ""
    print(f"{ins}\t{lab}\t{des}")
PY
)}")
    (( ${#lines[@]} >= 1 )) || return 1
    CLI_AC_REPLACE_START=${lines[1]%%$'\t'*}
    CLI_AC_REPLACE_END=${lines[1]#*$'\t'}
    local row ins rest lab des
    for row in "${lines[@]:1}"; do
      ins="${row%%$'\t'*}"
      rest="${row#*$'\t'}"
      lab="${rest%%$'\t'*}"
      des="${rest#*$'\t'}"
      CLI_AC_INSERTS+=("$ins")
      CLI_AC_LABELS+=("$lab")
      CLI_AC_DESCS+=("$des")
    done
    (( ${#CLI_AC_LABELS[@]} > 0 ))
  elif command -v jq &>/dev/null; then
    CLI_AC_REPLACE_START=$(command jq -r '.replace.start // 0' <<< "$resp")
    CLI_AC_REPLACE_END=$(command jq -r '.replace.end // 0' <<< "$resp")
    local ins lab des
    while IFS=$'\t' read -r ins lab des; do
      [[ -z "$ins" ]] && continue
      CLI_AC_INSERTS+=("$ins")
      CLI_AC_LABELS+=("$lab")
      CLI_AC_DESCS+=("$des")
    done < <(command jq -r '.items[] | [.insert,.label,(.description//"")] | @tsv' <<< "$resp")
    (( ${#CLI_AC_LABELS[@]} > 0 ))
  else
    return 1
  fi
}

_cli_ac_fetch() {
  _cli_ac_enabled || return 1
  command -v "$CLI_AC_BIN" &>/dev/null || return 1
  local resp
  # `--flag=value` so a line that starts with a dash is not read as an option.
  resp=$(command "$CLI_AC_BIN" query \
    --buffer="$BUFFER" \
    --cursor="$CURSOR" \
    --cwd="$PWD" 2>/dev/null) || return 1
  [[ -n "$resp" ]] || return 1
  _cli_ac_parse_response "$resp"
}

# --- menu -------------------------------------------------------------------

_cli_ac_reset_state() {
  CLI_AC_MENU_OPEN=0
  CLI_AC_MENU_KEY=""
  CLI_AC_LABELS=()
  CLI_AC_INSERTS=()
  CLI_AC_DESCS=()
}

# Drop the painted status while ZLE still owns the screen. Clearing a
# multi-line `zle -M` message after the command has started writing is what
# leaves the cursor mid-line on the next prompt.
_cli_ac_reset_display() {
  if (( CLI_AC_PAINTED )); then
    CLI_AC_PAINTED=0
    zle -M ""
  fi
  _cli_ac_reset_state
}

# True while the menu is open and still describes the current line.
_cli_ac_menu_active() {
  (( CLI_AC_MENU_OPEN && ${#CLI_AC_LABELS[@]} > 0 )) &&
    [[ "$CLI_AC_MENU_KEY" == "${BUFFER}|${CURSOR}" ]]
}

_cli_ac_paint() {
  local total=${#CLI_AC_LABELS[@]}
  if (( ! CLI_AC_MENU_OPEN || total == 0 )); then
    _cli_ac_reset_display
    return
  fi

  local -a rows
  local -i i first=1 last pad=0 max=$CLI_AC_MAX_LINES width=$(( COLUMNS - 1 ))
  local row
  (( max < 1 )) && max=1
  (( max > total )) && max=$total
  # Scroll so the selected row stays visible.
  (( CLI_AC_SELECTED > max )) && first=$(( CLI_AC_SELECTED - max + 1 ))
  last=$(( first + max - 1 ))

  for (( i = first; i <= last; i++ )); do
    (( ${#CLI_AC_LABELS[i]} > pad )) && pad=${#CLI_AC_LABELS[i]}
  done

  for (( i = first; i <= last; i++ )); do
    if (( i == CLI_AC_SELECTED )); then
      row="❯ "
    else
      row="  "
    fi
    if [[ -n "${CLI_AC_DESCS[i]}" ]]; then
      row+="${(r:pad:)CLI_AC_LABELS[i]}  ${CLI_AC_DESCS[i]}"
    else
      row+="${CLI_AC_LABELS[i]}"
    fi
    rows+=("${row[1,width]}")
  done
  row="  ${CLI_AC_SELECTED}/${total} · ↑↓ select · Tab insert · Esc close"
  rows+=("${row[1,width]}")

  # One row per line, in engine order. (`zle -R` with a list would sort the
  # rows and pack them into columns like a completion listing.)
  CLI_AC_PAINTED=1
  zle -M -- "${(F)rows}"
}

_cli_ac_refresh() {
  if ! _cli_ac_enabled; then
    _cli_ac_reset_display
    return 0
  fi
  # Only on a normal command line, and only once input has settled: while
  # more keys are already waiting (paste, fast typing) a lookup is wasted.
  [[ "$CONTEXT" == (start|cont) ]] || return 0
  (( PENDING > 0 || ${KEYS_QUEUED_COUNT:-0} > 0 )) && return 0
  if [[ -z "$BUFFER" ]]; then
    _cli_ac_reset_display
    return 0
  fi
  if _cli_ac_fetch; then
    CLI_AC_MENU_OPEN=1
    CLI_AC_SELECTED=1
    CLI_AC_MENU_KEY="${BUFFER}|${CURSOR}"
    _cli_ac_paint
  else
    _cli_ac_reset_display
  fi
  return 0
}

_cli_ac_insert_selection() {
  local ins="${CLI_AC_INSERTS[$CLI_AC_SELECTED]}"
  local -i start=$CLI_AC_REPLACE_START end=$CLI_AC_REPLACE_END
  (( end > ${#BUFFER} )) && end=${#BUFFER}
  (( start > end )) && start=$end
  (( start < 0 )) && start=0
  # Offsets are 0-based character positions; zsh subscripts are 1-based.
  BUFFER="${BUFFER[1,start]}${ins}${BUFFER[end+1,-1]}"
  CURSOR=$(( start + ${#ins} ))
  _cli_ac_reset_display
}

# --- keys -------------------------------------------------------------------

# Run whatever the key was bound to before this plugin took it over.
_cli_ac_run_original() {
  local widget="${CLI_AC_ORIG_KEYS[$KEYS]:-$1}"
  [[ -n "$widget" ]] && zle "$widget"
}

_cli_ac_expand_or_complete() {
  if _cli_ac_menu_active; then
    _cli_ac_insert_selection
    return
  fi
  _cli_ac_reset_display
  _cli_ac_run_original expand-or-complete
}

_cli_ac_menu_down() {
  if ! _cli_ac_menu_active; then
    _cli_ac_reset_display
    _cli_ac_run_original down-line-or-history
    return
  fi
  (( CLI_AC_SELECTED < ${#CLI_AC_LABELS[@]} )) && (( CLI_AC_SELECTED++ ))
  _cli_ac_paint
}

_cli_ac_menu_up() {
  # Above the first row there is nothing to select, so Up leaves the menu
  # and goes to the command history.
  if ! _cli_ac_menu_active || (( CLI_AC_SELECTED <= 1 )); then
    _cli_ac_reset_display
    _cli_ac_run_original up-line-or-history
    return
  fi
  (( CLI_AC_SELECTED-- ))
  _cli_ac_paint
}

_cli_ac_dismiss() {
  if (( CLI_AC_MENU_OPEN )); then
    _cli_ac_reset_display
    return
  fi
  _cli_ac_run_original ""
}

# Clear a painted multi-line status, then redraw only the edit line. Must
# run before accept-line / send-break so zsh does not unwind that status
# after the command has already written to the terminal.
_cli_ac_clear_before_leave() {
  if (( CLI_AC_PAINTED )); then
    CLI_AC_PAINTED=0
    # Clear the multi-line status. Do not pass "$BUFFER" to `zle -R` — that
    # argument is a status string, so it would re-echo the command under the
    # prompt and leave the cursor mid-line for the next prompt.
    zle -M ""
    zle -R
  fi
  _cli_ac_reset_state
}

zle -N _cli_ac_expand_or_complete
zle -N _cli_ac_menu_down
zle -N _cli_ac_menu_up
zle -N _cli_ac_dismiss

# Bindings left behind by earlier versions of this plugin. Only matters when
# this file is re-sourced in a shell that already loaded an older copy.
bindkey -M main -r '.self-insert' 2>/dev/null
[[ "$(bindkey -M main '^?')" == *cli-ac-wrap-backward-delete ]] && bindkey -M main '^?' backward-delete-char
[[ "$(bindkey -M main '^H')" == *cli-ac-wrap-backward-delete ]] && bindkey -M main '^H' backward-delete-char
[[ "$(bindkey -M main '^D')" == *cli-ac-wrap-delete-char ]] && bindkey -M main '^D' delete-char-or-list

# Take a key over, remembering the widget it was bound to so it keeps
# working whenever the menu has no use for the key.
_cli_ac_take_key() {
  local seq="$1" widget="$2" out orig
  if [[ -z "${CLI_AC_ORIG_KEYS[$seq]:-}" ]]; then
    out="$(bindkey -M main -- "$seq" 2>/dev/null)"
    orig="${out##* }"
    if [[ -n "$orig" && "$orig" != undefined-key && "$orig" != _cli_ac_* && "$orig" != \"* ]]; then
      CLI_AC_ORIG_KEYS[$seq]="$orig"
    fi
  fi
  bindkey -M main -- "$seq" "$widget"
}
_cli_ac_take_key $'\t'   _cli_ac_expand_or_complete
_cli_ac_take_key $'\e'   _cli_ac_dismiss
# Arrow keys, in both normal and application cursor mode.
_cli_ac_take_key $'\e[A' _cli_ac_menu_up
_cli_ac_take_key $'\eOA' _cli_ac_menu_up
_cli_ac_take_key $'\e[B' _cli_ac_menu_down
_cli_ac_take_key $'\eOB' _cli_ac_menu_down

# Wrap a ZLE widget by name. A wrapper already installed by another plugin
# stays in the chain; re-sourcing this file is a no-op for widgets we own.
_cli_ac_wrap_widget() {
  local name="$1" id="${1//-/_}" kind="$2" target
  case "${widgets[$name]:-}" in
    user:_cli_ac_wrapped_*) return 0 ;;
    user:*)
      zle -A "$name" "_cli_ac_orig_$id"
      target="_cli_ac_orig_$id"
      ;;
    builtin) target=".$name" ;;
    *) return 0 ;;
  esac
  case "$kind" in
    refresh)
      eval "_cli_ac_wrapped_$id() { zle $target; local rc=\$?; _cli_ac_refresh; return \$rc }"
      ;;
    leave)
      eval "_cli_ac_wrapped_$id() { _cli_ac_clear_before_leave; zle $target }"
      ;;
    *) return 0 ;;
  esac
  zle -N "$name" "_cli_ac_wrapped_$id"
}
() {
  local w
  for w in self-insert backward-delete-char vi-backward-delete-char \
           delete-char backward-kill-word vi-backward-kill-word; do
    _cli_ac_wrap_widget "$w" refresh
  done
  for w in accept-line send-break; do
    _cli_ac_wrap_widget "$w" leave
  done
}

# --- hooks ------------------------------------------------------------------

# Any other change to the line (cursor movement, kill, paste, history) leaves
# the menu describing a line that is gone: close it.
_cli_ac_pre_redraw() {
  if (( CLI_AC_MENU_OPEN )) && [[ "$CLI_AC_MENU_KEY" != "${BUFFER}|${CURSOR}" ]]; then
    _cli_ac_reset_display
  fi
  return 0
}

_cli_ac_line_finish() {
  # Display was already cleared in accept-line / send-break. Only reset
  # leftover state here (e.g. if some other widget accepted the line).
  CLI_AC_PAINTED=0
  _cli_ac_reset_state
  return 0
}

autoload -Uz add-zle-hook-widget 2>/dev/null
if typeset -f add-zle-hook-widget &>/dev/null; then
  add-zle-hook-widget line-init _cli_ac_ensure_daemon
  add-zle-hook-widget line-pre-redraw _cli_ac_pre_redraw
  add-zle-hook-widget line-finish _cli_ac_line_finish
fi

_cli_ac_ensure_daemon
