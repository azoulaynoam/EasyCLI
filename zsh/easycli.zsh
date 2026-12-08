# EasyCLI — zsh plugin
#
# Shows a suggestion menu under the prompt while you type. Suggestions come
# from the `easycli` engine; this file only handles keys and drawing.

: "${EASYCLI_BIN:=${CLI_AC_BIN:-easycli}}"
: "${EASYCLI_MAX_LINES:=${CLI_AC_MAX_LINES:-8}}"
: "${EASYCLI_STATE_DIR:=${CLI_AC_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/easycli}}"
[[ -n "${CLI_AC_DISABLE:-}" && -z "${EASYCLI_DISABLE:-}" ]] && EASYCLI_DISABLE=1
[[ -n "${CLI_AC_NO_DAEMON:-}" && -z "${EASYCLI_NO_DAEMON:-}" ]] && EASYCLI_NO_DAEMON=1

typeset -g EASYCLI_MENU_OPEN=0
typeset -g EASYCLI_PAINTED=0
typeset -g EASYCLI_SELECTED=1
typeset -g -a EASYCLI_LABELS=()
typeset -g -a EASYCLI_DESCS=()
typeset -g -a EASYCLI_INSERTS=()
typeset -g EASYCLI_REPLACE_START=0
typeset -g EASYCLI_REPLACE_END=0
# Buffer and cursor the open menu was computed for. The menu only acts on
# keys while the line still matches; any other edit makes it stale.
typeset -g EASYCLI_MENU_KEY=""
typeset -g EASYCLI_DEFER_REFRESH=0
typeset -g EASYCLI_SOCKET="${EASYCLI_STATE_DIR}/engine.sock"
# Widgets the keys we take over were bound to before, by key sequence.
typeset -gA EASYCLI_ORIG_KEYS
# Shared with the macOS menu bar app (~/.local/state/easycli/enabled).
_easycli_enabled() {
  [[ -n "${EASYCLI_DISABLE:-}" ]] && return 1
  local f="${EASYCLI_STATE_DIR}/enabled" val
  [[ -f "$f" ]] || return 0
  val=$(<"$f")
  val="${val//[$'\t\r\n ']/}"
  [[ "$val" != "0" && "$val" != [Ff][Aa][Ll][Ss][Ee] ]]
}

# --- daemon -----------------------------------------------------------------
# The daemon only makes lookups faster (it keeps specs and $PATH cached).
# Without it the engine answers each query in-process.

_easycli_daemon_alive() {
  [[ -S "$EASYCLI_SOCKET" ]] || return 1
  # The socket file outlives a daemon that was killed or lost to a reboot,
  # so its presence proves nothing: connect to find out.
  zmodload zsh/net/socket 2>/dev/null || return 0
  local REPLY
  zsocket "$EASYCLI_SOCKET" 2>/dev/null || return 1
  exec {REPLY}>&-
  return 0
}

_easycli_ensure_daemon() {
  [[ -n "${EASYCLI_NO_DAEMON:-}" ]] && return 0
  _easycli_daemon_alive && return 0
  command -v "$EASYCLI_BIN" &>/dev/null || return 0
  command mkdir -p "$EASYCLI_STATE_DIR" 2>/dev/null || return 0
  command "$EASYCLI_BIN" daemon </dev/null &>/dev/null &!
}

# --- engine query -----------------------------------------------------------

_easycli_parse_response() {
  local resp="$1"
  EASYCLI_LABELS=()
  EASYCLI_DESCS=()
  EASYCLI_INSERTS=()
  EASYCLI_SELECTED=1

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
    EASYCLI_REPLACE_START=${lines[1]%%$'\t'*}
    EASYCLI_REPLACE_END=${lines[1]#*$'\t'}
    local row ins rest lab des
    for row in "${lines[@]:1}"; do
      ins="${row%%$'\t'*}"
      rest="${row#*$'\t'}"
      lab="${rest%%$'\t'*}"
      des="${rest#*$'\t'}"
      EASYCLI_INSERTS+=("$ins")
      EASYCLI_LABELS+=("$lab")
      EASYCLI_DESCS+=("$des")
    done
    (( ${#EASYCLI_LABELS[@]} > 0 ))
  elif command -v jq &>/dev/null; then
    EASYCLI_REPLACE_START=$(command jq -r '.replace.start // 0' <<< "$resp")
    EASYCLI_REPLACE_END=$(command jq -r '.replace.end // 0' <<< "$resp")
    local ins lab des
    while IFS=$'\t' read -r ins lab des; do
      [[ -z "$ins" ]] && continue
      EASYCLI_INSERTS+=("$ins")
      EASYCLI_LABELS+=("$lab")
      EASYCLI_DESCS+=("$des")
    done < <(command jq -r '.items[] | [.insert,.label,(.description//"")] | @tsv' <<< "$resp")
    (( ${#EASYCLI_LABELS[@]} > 0 ))
  else
    return 1
  fi
}

_easycli_fetch() {
  _easycli_enabled || return 1
  command -v "$EASYCLI_BIN" &>/dev/null || return 1
  local resp
  # `--flag=value` so a line that starts with a dash is not read as an option.
  resp=$(command "$EASYCLI_BIN" query \
    --buffer="$BUFFER" \
    --cursor="$CURSOR" \
    --cwd="$PWD" 2>/dev/null) || return 1
  [[ -n "$resp" ]] || return 1
  _easycli_parse_response "$resp"
}

# --- menu -------------------------------------------------------------------

_easycli_reset_state() {
  EASYCLI_MENU_OPEN=0
  EASYCLI_MENU_KEY=""
  EASYCLI_LABELS=()
  EASYCLI_INSERTS=()
  EASYCLI_DESCS=()
}

# Drop the painted status while ZLE still owns the screen. Clearing a
# multi-line `zle -M` message after the command has started writing is what
# leaves the cursor mid-line on the next prompt.
_easycli_reset_display() {
  if (( EASYCLI_PAINTED )); then
    EASYCLI_PAINTED=0
    zle -M ""
  fi
  _easycli_reset_state
}

# True while the menu is open and still describes the current line.
_easycli_menu_active() {
  (( EASYCLI_MENU_OPEN && ${#EASYCLI_LABELS[@]} > 0 )) &&
    [[ "$EASYCLI_MENU_KEY" == "${BUFFER}|${CURSOR}" ]]
}

_easycli_paint() {
  local total=${#EASYCLI_LABELS[@]}
  if (( ! EASYCLI_MENU_OPEN || total == 0 )); then
    _easycli_reset_display
    return
  fi

  local -a rows
  local -i i first=1 last pad=0 max=$EASYCLI_MAX_LINES width=$(( COLUMNS - 1 ))
  local row
  (( max < 1 )) && max=1
  (( max > total )) && max=$total
  # Scroll so the selected row stays visible.
  (( EASYCLI_SELECTED > max )) && first=$(( EASYCLI_SELECTED - max + 1 ))
  last=$(( first + max - 1 ))

  for (( i = first; i <= last; i++ )); do
    (( ${#EASYCLI_LABELS[i]} > pad )) && pad=${#EASYCLI_LABELS[i]}
  done

  for (( i = first; i <= last; i++ )); do
    if (( i == EASYCLI_SELECTED )); then
      row="❯ "
    else
      row="  "
    fi
    if [[ -n "${EASYCLI_DESCS[i]}" ]]; then
      row+="${(r:pad:)EASYCLI_LABELS[i]}  ${EASYCLI_DESCS[i]}"
    else
      row+="${EASYCLI_LABELS[i]}"
    fi
    rows+=("${row[1,width]}")
  done
  row="  ${EASYCLI_SELECTED}/${total} · ↑↓ select · Tab insert · Esc close"
  rows+=("${row[1,width]}")

  # One row per line, in engine order. (`zle -R` with a list would sort the
  # rows and pack them into columns like a completion listing.)
  EASYCLI_PAINTED=1
  zle -M -- "${(F)rows}"
}

# True when the path under the cursor ends with `/` (directory just completed).
_easycli_path_dir_ready() {
  (( CURSOR >= 1 )) || return 1
  [[ "${BUFFER[1,CURSOR]}" == */ ]]
}

_easycli_post_edit_refresh() {
  if _easycli_path_dir_ready; then
    _easycli_refresh force
  else
    _easycli_refresh
  fi
}

_easycli_refresh() {
  # Pass `force` as the first argument to skip the input-settled guard (Tab insert).
  local -i force=0
  [[ "$1" == force ]] && force=1
  if ! _easycli_enabled; then
    _easycli_reset_display
    return 0
  fi
  # Only on a normal command line, and only once input has settled: while
  # more keys are already waiting (paste, fast typing) a lookup is wasted.
  [[ "$CONTEXT" == (start|cont|viins) ]] || return 0
  (( force )) || (( PENDING > 0 || ${KEYS_QUEUED_COUNT:-0} > 0 )) && return 0
  if [[ -z "$BUFFER" ]]; then
    _easycli_reset_display
    return 0
  fi
  if _easycli_fetch; then
    EASYCLI_MENU_OPEN=1
    EASYCLI_SELECTED=1
    EASYCLI_MENU_KEY="${BUFFER}|${CURSOR}"
    _easycli_paint
  else
    _easycli_reset_display
  fi
  return 0
}

_easycli_insert_selection() {
  local ins="${EASYCLI_INSERTS[$EASYCLI_SELECTED]}"
  local -i start=$EASYCLI_REPLACE_START end=$EASYCLI_REPLACE_END
  (( end > ${#BUFFER} )) && end=${#BUFFER}
  (( start > end )) && start=$end
  (( start < 0 )) && start=0
  # Offsets are 0-based character positions; zsh subscripts are 1-based.
  BUFFER="${BUFFER[1,start]}${ins}${BUFFER[end+1,-1]}"
  CURSOR=$(( start + ${#ins} ))
  # Nested path menus are refreshed on the next line-pre-redraw (see below).
  _easycli_reset_state
  if (( EASYCLI_PAINTED )); then
    EASYCLI_PAINTED=0
    zle -M ""
  fi
  EASYCLI_DEFER_REFRESH=1
  zle -R
  _easycli_refresh force
}

# --- keys -------------------------------------------------------------------

# Run whatever the key was bound to before this plugin took it over.
_easycli_run_original() {
  local widget="${EASYCLI_ORIG_KEYS[$KEYS]:-$1}"
  [[ -n "$widget" ]] && zle "$widget"
}

_easycli_expand_or_complete() {
  if _easycli_menu_active; then
    _easycli_insert_selection
    return
  fi
  _easycli_reset_display
  _easycli_run_original expand-or-complete
}

_easycli_menu_down() {
  if ! _easycli_menu_active; then
    _easycli_reset_display
    _easycli_run_original down-line-or-history
    return
  fi
  (( EASYCLI_SELECTED < ${#EASYCLI_LABELS[@]} )) && (( EASYCLI_SELECTED++ ))
  _easycli_paint
}

_easycli_menu_up() {
  # Above the first row there is nothing to select, so Up leaves the menu
  # and goes to the command history.
  if ! _easycli_menu_active || (( EASYCLI_SELECTED <= 1 )); then
    _easycli_reset_display
    _easycli_run_original up-line-or-history
    return
  fi
  (( EASYCLI_SELECTED-- ))
  _easycli_paint
}

_easycli_dismiss() {
  if (( EASYCLI_MENU_OPEN )); then
    _easycli_reset_display
    return
  fi
  _easycli_run_original ""
}

# Clear a painted multi-line status, then redraw only the edit line. Must
# run before accept-line / send-break so zsh does not unwind that status
# after the command has already written to the terminal.
_easycli_clear_before_leave() {
  if (( EASYCLI_PAINTED )); then
    EASYCLI_PAINTED=0
    # Clear the multi-line status. Do not pass "$BUFFER" to `zle -R` — that
    # argument is a status string, so it would re-echo the command under the
    # prompt and leave the cursor mid-line for the next prompt.
    zle -M ""
    zle -R
  fi
  _easycli_reset_state
}

zle -N _easycli_expand_or_complete
zle -N _easycli_menu_down
zle -N _easycli_menu_up
zle -N _easycli_dismiss

# Bindings left behind by earlier versions of this plugin. Only matters when
# this file is re-sourced in a shell that already loaded an older copy.
bindkey -M main -r '.self-insert' 2>/dev/null
[[ "$(bindkey -M main '^?')" == *cli-ac-wrap-backward-delete ]] && bindkey -M main '^?' backward-delete-char
[[ "$(bindkey -M main '^H')" == *cli-ac-wrap-backward-delete ]] && bindkey -M main '^H' backward-delete-char
[[ "$(bindkey -M main '^D')" == *cli-ac-wrap-delete-char ]] && bindkey -M main '^D' delete-char-or-list

# Take a key over, remembering the widget it was bound to so it keeps
# working whenever the menu has no use for the key.
_easycli_take_key() {
  local seq="$1" widget="$2" out orig
  if [[ -z "${EASYCLI_ORIG_KEYS[$seq]:-}" ]]; then
    out="$(bindkey -M main -- "$seq" 2>/dev/null)"
    orig="${out##* }"
    if [[ -n "$orig" && "$orig" != undefined-key && "$orig" != _easycli_* && "$orig" != \"* ]]; then
      EASYCLI_ORIG_KEYS[$seq]="$orig"
    fi
  fi
  bindkey -M main -- "$seq" "$widget"
}
_easycli_take_key $'\t'   _easycli_expand_or_complete
_easycli_take_key $'\e'   _easycli_dismiss
# Arrow keys, in both normal and application cursor mode.
_easycli_take_key $'\e[A' _easycli_menu_up
_easycli_take_key $'\eOA' _easycli_menu_up
_easycli_take_key $'\e[B' _easycli_menu_down
_easycli_take_key $'\eOB' _easycli_menu_down

# Wrap a ZLE widget by name. A wrapper already installed by another plugin
# stays in the chain; re-sourcing this file is a no-op for widgets we own.
_easycli_wrap_widget() {
  local name="$1" id="${1//-/_}" kind="$2" target
  case "${widgets[$name]:-}" in
    user:_easycli_wrapped_*) return 0 ;;
    user:*)
      zle -A "$name" "_easycli_orig_$id"
      target="_easycli_orig_$id"
      ;;
    builtin) target=".$name" ;;
    *) return 0 ;;
  esac
  case "$kind" in
    refresh)
      eval "_easycli_wrapped_$id() { zle $target; local rc=\$?; _easycli_post_edit_refresh; return \$rc }"
      ;;
    leave)
      eval "_easycli_wrapped_$id() { _easycli_clear_before_leave; zle $target }"
      ;;
    *) return 0 ;;
  esac
  zle -N "$name" "_easycli_wrapped_$id"
}
() {
  local w
  for w in self-insert backward-delete-char vi-backward-delete-char \
           delete-char backward-kill-word vi-backward-kill-word; do
    _easycli_wrap_widget "$w" refresh
  done
  for w in accept-line send-break; do
    _easycli_wrap_widget "$w" leave
  done
}

# --- hooks ------------------------------------------------------------------

# Any other change to the line (cursor movement, kill, paste, history) leaves
# the menu describing a line that is gone: close it.
_easycli_pre_redraw() {
  if (( EASYCLI_MENU_OPEN )) && [[ "$EASYCLI_MENU_KEY" != "${BUFFER}|${CURSOR}" ]]; then
    _easycli_reset_display
  fi
  if (( EASYCLI_DEFER_REFRESH )); then
    EASYCLI_DEFER_REFRESH=0
    _easycli_refresh force
  fi
  return 0
}

_easycli_line_finish() {
  # Display was already cleared in accept-line / send-break. Only reset
  # leftover state here (e.g. if some other widget accepted the line).
  EASYCLI_PAINTED=0
  _easycli_reset_state
  return 0
}

autoload -Uz add-zle-hook-widget 2>/dev/null
if typeset -f add-zle-hook-widget &>/dev/null; then
  add-zle-hook-widget line-init _easycli_ensure_daemon
  add-zle-hook-widget line-pre-redraw _easycli_pre_redraw
  add-zle-hook-widget line-finish _easycli_line_finish
fi

_easycli_ensure_daemon
