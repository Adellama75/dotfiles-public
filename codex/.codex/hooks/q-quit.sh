#!/usr/bin/env bash
# UserPromptSubmit hook: submitting a bare "q" quits Codex CLI and closes the
# terminal behind it, matching ~/.claude/hooks/q-quit.sh and ~/.gemini/config/hooks/q-quit.sh.
#
# Safety guards:
# - Never targets `codex app-server` (the shared managed daemon) or headless subcommands
#   (exec, review, queue, mcp, etc.) — only an interactive TUI codex attached to a /dev/pts/*.
# - Under the shared daemon the hook is not a child of the TUI; tui-find.sh works out which window
#   the prompt came from and refuses to guess when two are equally likely.
# - Uses the fd-3 handshake with `setsid -f` so the closer survives Codex SIGKILLing the hook.

IFS= read -r -d '' input || true

# Pure-bash fast path: every prompt runs this hook, so skip the rest without spawning jq.
re='"prompt"[[:space:]]*:[[:space:]]*"([[:space:]]|\\[nrt])*q([[:space:]]|\\[nrt])*"'
[[ $input =~ $re ]] || exit 0
{ IFS= read -r prompt; IFS= read -r cwd; } < <(jq -r '((.prompt // "") | gsub("\\s+"; "")), (.cwd // "")' <<<"$input" 2>/dev/null)
[[ $prompt == q ]] || exit 0

# Find the TUI the prompt was typed into: an ancestor when Codex runs hooks itself, a client of the
# shared daemon otherwise (see tui-find.sh). readlink -f: this file is a stow symlink into the repo.
. "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/tui-find.sh" || exit 0
codex_tui_find "$cwd"
case $? in
  0) ;;
  2) echo "q: two Codex windows had input in the last few seconds, so it's unclear which one to close. Try q again in ~15 s, or use /quit." >&2
     exit 2 ;;
  *) exit 0 ;;
esac
pid=$tui_pid
codex_tui_env   # TMUX, TMUX_PANE of the TUI, not of this hook (under the daemon they'd be someone else's)

# session leader of codex's terminal = the shell that owns it; only HUP a shell
stat=$(cat "/proc/$pid/stat" 2>/dev/null) || stat=
stat=${stat##*) }
read -r _ _ _ leader _ <<<"$stat"
case $(cat "/proc/$leader/comm" 2>/dev/null) in bash|zsh|sh|dash|fish) ;; *) leader= ;; esac

exec 3< <(
  setsid -f bash -c '
    printf "ok\n" >&3
    exec 3>&-
    pid=$1 leader=$2 pane=$3 sock=$4
    tmux() { if [ -n "$sock" ]; then command tmux -S "$sock" "$@"; else command tmux "$@"; fi; }
    wait_codex() { local n=${1:-200}; for ((i=0; i<n; i++)); do kill -0 "$pid" 2>/dev/null || return 0; sleep 0.01; done; return 1; }
    if [ -n "$pane" ] && command -v tmux >/dev/null; then
      s=$(tmux display -p -t "$pane" "#{session_id}") || exit 0
      if [ "$(tmux list-panes -s -t "$s" | wc -l)" -le 1 ]; then
        tmux detach-client -s "$s" -E "exit 42"
        kill -TERM "$pid" 2>/dev/null || true
        wait_codex 200 || kill -HUP "$pid" 2>/dev/null || true
        tmux kill-session -t "$s"
      else
        kill -TERM "$pid" 2>/dev/null || true
        wait_codex 50 || kill -HUP "$pid" 2>/dev/null || true
        tmux kill-pane -t "$pane"
      fi
    elif [ -n "$leader" ]; then
      kill -TERM "$pid" 2>/dev/null || true
      wait_codex 15 || true
      kill -HUP "$leader" 2>/dev/null || true
    fi
  ' _ "$pid" "$leader" "${TMUX_PANE:-}" "${TMUX%%,*}" 3>&1 </dev/null >/dev/null 2>&1
)
read -r -t 2 _ <&3
exec 3<&-

# Exit 2 immediately so Codex blocks "q" from ever reaching the model while the closer shuts it down.
echo "bye" >&2
exit 2
