#!/usr/bin/env bash
# UserPromptSubmit hook: submitting a bare "d", "detach", or "/detach"
# detaches the current Codex CLI session immediately without calling the model
# (matching ~/.claude/hooks/d-detach.sh and ~/.gemini/config/hooks/d-detach.sh).
#
# Safety guards match q-quit.sh: never targets `codex app-server` or headless
# subcommands — only an interactive TUI codex attached to a /dev/pts/*.

IFS= read -r -d '' input || true

# Pure-bash fast-path: skip 99.9% of prompts without spawning jq.
re='"prompt"[[:space:]]*:[[:space:]]*"([[:space:]]|\\[nrt])*(d|detach|/detach)([[:space:]]|\\[nrt])*"'
[[ $input =~ $re ]] || exit 0

parsed=$(jq -r '(.prompt // "") | gsub("^\\s+|\\s+$"; "")' <<<"$input" 2>/dev/null) || exit 0
case "$parsed" in
  d|detach|/detach) ;;
  *) exit 0 ;;
esac

# Walk up /proc to the nearest interactive codex TUI binary.
pid=$$
found=0
while (( pid > 1 )); do
  exe=$(readlink "/proc/$pid/exe" 2>/dev/null)
  base=${exe##*/}
  base=${base% (deleted)}
  if [[ $base == codex ]]; then
    interactive=1
    idx=0
    while IFS= read -r -d '' arg; do
      if (( idx > 0 )); then
        case "$arg" in
          --) break ;;
          app-server|exec|e|review|mcp|queue|login|logout|cloud|debug|sandbox|doctor|update|features|completion|exec-server|remote-control|archive|delete|unarchive|migrate-rollouts)
            interactive=0; break ;;
        esac
      fi
      (( ++idx ))
    done <"/proc/$pid/cmdline" 2>/dev/null
    fd0=$(readlink "/proc/$pid/fd/0" 2>/dev/null)
    if (( interactive )) && [[ $fd0 == /dev/pts/* ]]; then
      found=1
      break
    fi
  fi
  stat=$(cat "/proc/$pid/stat" 2>/dev/null) || { pid=1; break; }
  stat=${stat##*) }
  read -r _ pid _ <<<"$stat"
done
(( found )) || exit 0

# Recover terminal env vars from the codex process (Codex strips env in hooks).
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
  printf '%s\n' "$1" >&2
  exit 2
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
