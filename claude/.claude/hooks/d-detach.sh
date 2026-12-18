#!/usr/bin/env bash
# UserPromptSubmit hook: submitting a bare "d", "detach", or "/detach"
# detaches the current session immediately without calling the model (matching
# ~/.gemini/config/hooks/d-detach.sh and ~/.codex/hooks/d-detach.sh).
#
# Behaviour:
#   - Inside tmux (cumin): detaches every client from this session (`t` or
#     `cumin-reopen` brings it back; cumin-shell drops to a local lavender shell).
#   - Local bare kitty (lavender, outside tmux and not over SSH): aliases to
#     /background via `kitty-bg push` (moves the live kitty window into the
#     hidden background kitty OS window; `t` or `Alt-t` brings it back).
#   - Neither: blocks the bare prompt and reports that cleanly.

IFS= read -r -d '' input || true

# Pure-bash fast-path: skip 99.9% of prompts without spawning jq.
re='"prompt"[[:space:]]*:[[:space:]]*"([[:space:]]|\\[nrt])*(d|detach|/detach)([[:space:]]|\\[nrt])*"'
[[ $input =~ $re ]] || exit 0

parsed=$(jq -r '(.prompt // "") | gsub("^\\s+|\\s+$"; "")' <<<"$input" 2>/dev/null) || exit 0
case "$parsed" in
  d|detach|/detach) ;;
  *) exit 0 ;;
esac

# Walk up /proc to the nearest claude process.
pid=$$
while (( pid > 1 )); do
  exe=$(readlink "/proc/$pid/exe" 2>/dev/null)
  [[ $exe == */claude/versions/* || ${exe##*/} == claude ]] && break
  stat=$(cat "/proc/$pid/stat" 2>/dev/null) || { pid=1; break; }
  stat=${stat##*) }
  read -r _ pid _ <<<"$stat"
done
(( pid > 1 )) || exit 0

# Never hijack headless or Remote Control bridge invocations.
idx=0
while IFS= read -r -d '' arg; do
  if (( idx > 0 )); then
    case "$arg" in
      --) break ;;
      -p|--print|--sdk-url|--sdk-url=*) exit 0 ;;
    esac
  fi
  (( ++idx ))
done <"/proc/$pid/cmdline" 2>/dev/null

# Recover terminal env vars from the claude process if stripped in the hook env.
if [ -r "/proc/$pid/environ" ]; then
  while IFS='=' read -r -d '' k v; do
    case "$k" in
      TMUX|TMUX_PANE|KITTY_WINDOW_ID|KITTY_LISTEN_ON|KITTY_PID|SSH_CONNECTION|SSH_CLIENT)
        [ -z "${!k:-}" ] && [ -n "$v" ] && printf -v "$k" '%s' "$v"
        ;;
    esac
  done <"/proc/$pid/environ"
fi

block_with() {
  jq -nc --arg msg "$1" '{decision:"block",reason:$msg}'
  exit 0
}

if [ -n "${TMUX_PANE:-}" ] && command -v tmux >/dev/null 2>&1; then
  tmux_args=()
  if [ -n "${TMUX:-}" ]; then
    sock=${TMUX%%,*}
    [ -n "$sock" ] && tmux_args=(-S "$sock")
  fi
  sid=$(tmux "${tmux_args[@]}" display-message -p -t "$TMUX_PANE" '#{session_id}' 2>/dev/null) || sid=
  sess=$(tmux "${tmux_args[@]}" display-message -p -t "$TMUX_PANE" '#S' 2>/dev/null) || sess=
  if [ -n "$sid" ]; then
    tmux "${tmux_args[@]}" detach-client -s "$sid" >/dev/null 2>&1 || true
    block_with "detached ${sess:-$sid}"
  fi
  block_with "not inside an active tmux session — nothing to detach"
fi

if [ -n "${KITTY_WINDOW_ID:-}" ] && [ -z "${SSH_CONNECTION:-}${SSH_CLIENT:-}" ]; then
  kbg=$(command -v kitty-bg 2>/dev/null || echo "$HOME/.local/bin/kitty-bg")
  if [ -x "$kbg" ]; then
    kargs=()
    [ -n "${KITTY_LISTEN_ON:-}" ] && kargs+=(--to "$KITTY_LISTEN_ON")
    kargs+=(push "$KITTY_WINDOW_ID")
    if out=$("$kbg" "${kargs[@]}" 2>&1); then
      block_with "${out%%$'\n'*}"
    else
      block_with "detach failed: ${out%%$'\n'*}"
    fi
  fi
  block_with "kitty-bg not found at $kbg"
fi

block_with "not inside tmux or local kitty — nothing to detach"
