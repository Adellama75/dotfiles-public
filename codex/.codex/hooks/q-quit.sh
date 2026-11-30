#!/usr/bin/env bash
# UserPromptSubmit hook: submitting a bare "q" quits Codex CLI and closes the
# terminal behind it, matching ~/.claude/hooks/q-quit.sh and ~/.gemini/config/hooks/q-quit.sh.
#
# Safety guards:
# - Never targets `codex app-server` (the shared managed daemon) or headless subcommands
#   (exec, review, queue, mcp, etc.) — only an interactive TUI codex attached to a /dev/pts/*.
# - Uses the fd-3 handshake with `setsid -f` so the closer survives Codex SIGKILLing the hook.

prompt=$(jq -r '.prompt // empty' 2>/dev/null)
[[ ${prompt//[[:space:]]/} == q ]] || exit 0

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

# session leader of codex's terminal = the shell that owns it; only HUP a shell
stat=$(cat "/proc/$pid/stat" 2>/dev/null) || stat=
stat=${stat##*) }
read -r _ _ _ leader _ <<<"$stat"
case $(cat "/proc/$leader/comm" 2>/dev/null) in bash|zsh|sh|dash|fish) ;; *) leader= ;; esac

exec 3< <(
  setsid -f bash -c '
    printf "ok\n" >&3
    exec 3>&-
    pid=$1 leader=$2 pane=$3
    wait_codex() { for _ in $(seq 40); do kill -0 "$pid" 2>/dev/null || return 0; sleep 0.05; done; return 1; }
    if [ -n "$pane" ] && command -v tmux >/dev/null; then
      s=$(tmux display -p -t "$pane" "#{session_id}") || exit 0
      if [ "$(tmux list-panes -s -t "$s" | wc -l)" -le 1 ]; then
        tmux detach-client -s "$s" -E "exit 42"
        kill -TERM "$pid" 2>/dev/null || true
        wait_codex || kill -HUP "$pid" 2>/dev/null || true
        tmux kill-session -t "$s"
      else
        kill -TERM "$pid" 2>/dev/null || true
        wait_codex || kill -HUP "$pid" 2>/dev/null || true
        tmux kill-pane -t "$pane"
      fi
    elif [ -n "$leader" ]; then
      kill -TERM "$pid" 2>/dev/null || true
      wait_codex || kill -HUP "$pid" 2>/dev/null || true
      kill -HUP "$leader" 2>/dev/null || true
    fi
  ' _ "$pid" "$leader" "${TMUX_PANE:-}" 3>&1 </dev/null >/dev/null 2>&1
)
read -r -t 2 _ <&3
exec 3<&-

# Exit 2 immediately so Codex blocks "q" from ever reaching the model while the closer shuts it down.
echo "bye" >&2
exit 2
