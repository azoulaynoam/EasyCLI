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
typeset -g -a EASYCLI_RAW_LABELS=()
typeset -g -a EASYCLI_RAW_DESCS=()
typeset -g -a EASYCLI_RAW_INSERTS=()
typeset -g -a EASYCLI_RAW_IS_DIR=()
typeset -g EASYCLI_PATH_VIEW=dirs
typeset -g EASYCLI_PATH_SPLIT=0
typeset -g EASYCLI_REPLACE_START=0
typeset -g EASYCLI_REPLACE_END=0
# Buffer and cursor the open menu was computed for. The menu only acts on
# keys while the line still matches; any other edit makes it stale.
typeset -g EASYCLI_MENU_KEY=""
typeset -g EASYCLI_PAINT_QUEUED=0
# Fixed-height multiline status avoids ghost lines when scrolling the menu.
typeset -g EASYCLI_MSG_SLOTS=0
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
  EASYCLI_RAW_LABELS=()
  EASYCLI_RAW_DESCS=()
  EASYCLI_RAW_INSERTS=()
  EASYCLI_RAW_IS_DIR=()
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
    is_dir="1" if des == "directory" or ins.endswith("/") or lab.endswith("/") else "0"
    print(f"{ins}\t{lab}\t{des}\t{is_dir}")
PY
)}")
    (( ${#lines[@]} >= 1 )) || return 1
    EASYCLI_REPLACE_START=${lines[1]%%$'\t'*}
    EASYCLI_REPLACE_END=${lines[1]#*$'\t'}
    local row ins rest lab des is_dir
    for row in "${lines[@]:1}"; do
      ins="${row%%$'\t'*}"
      rest="${row#*$'\t'}"
      lab="${rest%%$'\t'*}"
      rest="${rest#*$'\t'}"
      des="${rest%%$'\t'*}"
      is_dir="${rest#*$'\t'}"
      EASYCLI_RAW_INSERTS+=("$ins")
      EASYCLI_RAW_LABELS+=("$lab")
      EASYCLI_RAW_DESCS+=("$des")
      EASYCLI_RAW_IS_DIR+=("$is_dir")
    done
    (( ${#EASYCLI_RAW_LABELS[@]} > 0 )) || return 1
    _easycli_apply_path_view
    (( ${#EASYCLI_LABELS[@]} > 0 ))
  elif command -v jq &>/dev/null; then
    EASYCLI_REPLACE_START=$(command jq -r '.replace.start // 0' <<< "$resp")
    EASYCLI_REPLACE_END=$(command jq -r '.replace.end // 0' <<< "$resp")
    local ins lab des is_dir
    while IFS=$'\t' read -r ins lab des is_dir; do
      [[ -z "$ins" ]] && continue
      EASYCLI_RAW_INSERTS+=("$ins")
      EASYCLI_RAW_LABELS+=("$lab")
      EASYCLI_RAW_DESCS+=("$des")
      EASYCLI_RAW_IS_DIR+=("$is_dir")
    done < <(command jq -r '.items[] | [.insert,.label,(.description//""), (if (.description//"") == "directory" or (.insert | endswith("/")) or (.label | endswith("/")) then "1" else "0" end)] | @tsv' <<< "$resp")
    (( ${#EASYCLI_RAW_LABELS[@]} > 0 )) || return 1
    _easycli_apply_path_view
    (( ${#EASYCLI_LABELS[@]} > 0 ))
  else
    return 1
  fi
}

# Show directories or files when both exist; otherwise show the full list.
_easycli_apply_path_view() {
  local -i i n=${#EASYCLI_RAW_LABELS[@]} has_dir=0 has_file=0
  EASYCLI_LABELS=()
  EASYCLI_DESCS=()
  EASYCLI_INSERTS=()
  for (( i = 1; i <= n; i++ )); do
    if (( EASYCLI_RAW_IS_DIR[i] )); then
      (( has_dir++ ))
    else
      (( has_file++ ))
    fi
  done
  if (( has_dir == 0 || has_file == 0 )); then
    EASYCLI_PATH_SPLIT=0
    EASYCLI_LABELS=("${EASYCLI_RAW_LABELS[@]}")
    EASYCLI_DESCS=("${EASYCLI_RAW_DESCS[@]}")
    EASYCLI_INSERTS=("${EASYCLI_RAW_INSERTS[@]}")
    return 0
  fi
  EASYCLI_PATH_SPLIT=1
  for (( i = 1; i <= n; i++ )); do
    if [[ "$EASYCLI_PATH_VIEW" == dirs ]] && (( ! EASYCLI_RAW_IS_DIR[i] )); then
      continue
    fi
    if [[ "$EASYCLI_PATH_VIEW" == files ]] && (( EASYCLI_RAW_IS_DIR[i] )); then
      continue
    fi
    EASYCLI_INSERTS+=("${EASYCLI_RAW_INSERTS[i]}")
    EASYCLI_LABELS+=("${EASYCLI_RAW_LABELS[i]}")
    EASYCLI_DESCS+=("${EASYCLI_RAW_DESCS[i]}")
  done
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
  EASYCLI_RAW_LABELS=()
  EASYCLI_RAW_INSERTS=()
  EASYCLI_RAW_DESCS=()
  EASYCLI_RAW_IS_DIR=()
  EASYCLI_PATH_SPLIT=0
  EASYCLI_MSG_SLOTS=0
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
  # Keep a constant status height while the menu is open (scroll / arrow keys).
  while (( ${#rows[@]} < max )); do
    rows+=("")
  done
  row="  ${EASYCLI_SELECTED}/${total} · ↑↓ select · Tab insert · Esc close"
  if (( EASYCLI_PATH_SPLIT )); then
    if [[ "$EASYCLI_PATH_VIEW" == dirs ]]; then
      row+=" · Shift+Tab files"
    else
      row+=" · Shift+Tab directories"
    fi
  fi
  rows+=("${row[1,width]}")

  local -i target=$(( max + 1 ))
  while (( ${#rows[@]} < target )); do
    rows+=("")
  done
  while (( ${#rows[@]} < EASYCLI_MSG_SLOTS )); do
    rows+=("")
  done
  EASYCLI_MSG_SLOTS=${#rows[@]}

  # One row per line, in engine order. (`zle -R` with a list would sort the
  # rows and pack them into columns like a completion listing.)
  if (( EASYCLI_PAINTED )); then
    zle -M ""
  fi
  EASYCLI_PAINTED=1
  zle -M -- "${(F)rows}"
}

# Run after the active ZLE widget returns so `zle -M` is not drawn on the prompt.
_easycli_schedule_paint() {
  EASYCLI_PAINTED=0
  zle -a _easycli_paint_deferred
}

# `zle -M` must run after the edit line is on screen. line-pre-redraw fires
# *before* that redraw, so queue paint for after the redraw widget returns.
_easycli_queue_paint() {
  (( EASYCLI_PAINT_QUEUED )) && return 0
  EASYCLI_PAINT_QUEUED=1
  zle -a _easycli_paint_deferred
}

_easycli_paint_deferred() {
  EASYCLI_PAINT_QUEUED=0
  (( EASYCLI_MENU_OPEN )) || return 0
  [[ "$EASYCLI_MENU_KEY" == "${BUFFER}|${CURSOR}" ]] || return 0
  (( ${#EASYCLI_LABELS[@]} > 0 )) || return 0
  _easycli_paint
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
  if (( ! force )); then
    (( PENDING > 0 || ${KEYS_QUEUED_COUNT:-0} > 0 )) && return 0
  fi
  if [[ -z "$BUFFER" ]]; then
    _easycli_reset_display
    return 0
  fi
  if _easycli_fetch; then
    EASYCLI_MENU_OPEN=1
    EASYCLI_SELECTED=1
    EASYCLI_MENU_KEY="${BUFFER}|${CURSOR}"
    EASYCLI_PAINTED=0
    zle -R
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
  _easycli_reset_state
  if (( EASYCLI_PAINTED )); then
    EASYCLI_PAINTED=0
    zle -M ""
  fi
  # Painting inside the Tab widget is cleared when expand-or-complete returns;
  # queue refresh so it runs after this widget exits (same as typing a key).
  zle -a _easycli_refresh_after_tab
}

_easycli_refresh_after_tab() {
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
  if (( EASYCLI_SELECTED >= ${#EASYCLI_LABELS[@]} )); then
    EASYCLI_SELECTED=1
  else
    (( EASYCLI_SELECTED++ ))
  fi
  _easycli_schedule_paint
}

_easycli_menu_up() {
  if ! _easycli_menu_active; then
    _easycli_reset_display
    _easycli_run_original up-line-or-history
    return
  fi
  if (( EASYCLI_SELECTED <= 1 )); then
    EASYCLI_SELECTED=${#EASYCLI_LABELS[@]}
  else
    (( EASYCLI_SELECTED-- ))
  fi
  _easycli_schedule_paint
}

_easycli_toggle_path_view() {
  if ! _easycli_menu_active || (( ! EASYCLI_PATH_SPLIT )); then
    return 0
  fi
  if [[ "$EASYCLI_PATH_VIEW" == dirs ]]; then
    EASYCLI_PATH_VIEW=files
  else
    EASYCLI_PATH_VIEW=dirs
  fi
  _easycli_apply_path_view
  if (( ${#EASYCLI_LABELS[@]} == 0 )); then
    _easycli_reset_display
    return 0
  fi
  (( EASYCLI_SELECTED > ${#EASYCLI_LABELS[@]} )) && EASYCLI_SELECTED=${#EASYCLI_LABELS[@]}
  (( EASYCLI_SELECTED < 1 )) && EASYCLI_SELECTED=1
  _easycli_schedule_paint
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
zle -N _easycli_refresh_after_tab
zle -N _easycli_paint_deferred
zle -N _easycli_menu_down
zle -N _easycli_menu_up
zle -N _easycli_toggle_path_view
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
# Shift+Tab — toggle directories / files when both are in the list.
_easycli_take_key $'\e[Z' _easycli_toggle_path_view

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
  if (( EASYCLI_MENU_OPEN )) && [[ "$EASYCLI_MENU_KEY" == "${BUFFER}|${CURSOR}" ]]; then
    if (( ${#EASYCLI_LABELS[@]} > 0 && ! EASYCLI_PAINTED )); then
      _easycli_queue_paint
      return 0
    fi
  fi
  if (( EASYCLI_MENU_OPEN )) && [[ "$EASYCLI_MENU_KEY" != "${BUFFER}|${CURSOR}" ]]; then
    _easycli_reset_display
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
