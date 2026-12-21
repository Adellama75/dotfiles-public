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

{ IFS= read -r parsed; IFS= read -r cwd; } < <(jq -r '((.prompt // "") | gsub("^\\s+|\\s+$"; "")), (.cwd // "")' <<<"$input" 2>/dev/null) || exit 0
case "$parsed" in
  d|detach|/detach) ;;
  *) exit 0 ;;
esac

block_with() {
  printf '%s\n' "$1" >&2
  exit 2
}

# Find the TUI the prompt was typed into: an ancestor when Codex runs hooks itself, a client of the
# shared daemon otherwise (see tui-find.sh). readlink -f: this file is a stow symlink into the repo.
. "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/tui-find.sh" || exit 0
codex_tui_find "$cwd"
case $? in
  0) ;;
  2) block_with "detach: two Codex windows had input in the last few seconds, so it's unclear which one to detach. Try again in ~15 s." ;;
  *) exit 0 ;;
esac
codex_tui_env   # terminal variables of the TUI, not of this hook (under the daemon they'd be someone else's)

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
