#!/usr/bin/env bash
# PreInvocation hook: submitting a bare "q" quits agy (Antigravity CLI) and
# closes the terminal behind it, matching ~/.claude/hooks/q-quit.sh.
#
# How: SIGTERM the nearest ancestor that is the agy binary while this hook is
# still running, so agy exits cleanly (~0.25s) before calling the model or
# showing any output. The terminate JSON after sleep 2 is only a fallback in
# case the kill didn't land.
#
# Then close the terminal behind it too, via a double-forked closer (interactive
# sessions only; headless -p/--print/--prompt/acp only exits agy):
#   in tmux, last pane   -> detach its clients with exit code 42 RIGHT AWAY
#                           (cumin-shell on lavender closes the kitty window on
#                           42), then kill the session once agy has exited.
#   in tmux, other panes -> after agy exits, kill just this pane
#   no tmux              -> SIGHUP the terminal's session-leader shell after
#                           0.05s (kitty window / Termux session closes right
#                           away with close_on_child_death yes). agy exits its
#                           TUI ~1-2ms after SIGTERM and catches SIGHUP while
#                           finishing its LS/SQLite/MCP teardown (~0.25s) in
#                           the background.

prompt=$(jq -r '.lastUserInput // empty' 2>/dev/null)
[[ ${prompt//[[:space:]]/} == q ]] || { printf '{}\n'; exit 0; }

# Walk up the process tree to the nearest agy process. If agy self-updated
# mid-session, /proc/<pid>/exe may point to agy.<timestamp>.old or end in
# " (deleted)".
pid=$$
while (( pid > 1 )); do
  exe=$(readlink "/proc/$pid/exe" 2>/dev/null)
  base=${exe##*/}
  base=${base% (deleted)}
  [[ $base == agy || $base == agy.[0-9]*.old ]] && break
  stat=$(cat "/proc/$pid/stat" 2>/dev/null) || { pid=1; break; }
  stat=${stat##*) }
  read -r _ pid _ <<<"$stat"
done
(( pid > 1 )) || { printf '{}\n'; exit 0; }   # not found (e.g. Antigravity IDE/App): let "q" through

# Skip closing the terminal for headless invocations (-p/--print/--prompt/acp).
interactive=1
idx=0
while IFS= read -r -d '' arg; do
  if (( idx > 0 )); then
    [[ $idx == 1 && $arg == acp ]] && { interactive=0; break; }
    case "$arg" in
      --) break ;;
      -p|--print|--prompt|-p=*|--print=*|--prompt=*) interactive=0; break ;;
    esac
  fi
  (( ++idx ))
done <"/proc/$pid/cmdline" 2>/dev/null

if (( interactive )); then
  # session leader of agy's terminal = the shell that owns it; only HUP a shell
  stat=$(cat "/proc/$pid/stat" 2>/dev/null) || stat=
  stat=${stat##*) }
  read -r _ _ _ leader _ <<<"$stat"
  case $(cat "/proc/$leader/comm" 2>/dev/null) in bash|zsh|sh|dash|fish) ;; *) leader= ;; esac

  # Handshake over fd 3 so we don't SIGTERM agy until the closer has actually
  # called setsid() and exec'd bash in its own session: agy SIGKILLs the hook's
  # process group within ~1ms of receiving SIGTERM, which otherwise kills a
  # backgrounded `setsid -f ... &` before it can detach.
  exec 3< <(
    setsid -f bash -c '
      printf "ok\n" >&3
      exec 3>&-
      pid=$1 leader=$2 pane=$3
      # wait for agy to exit, at most 5s
      wait_agy() { for _ in $(seq 100); do kill -0 "$pid" 2>/dev/null || return; sleep 0.05; done; }
      if [ -n "$pane" ] && command -v tmux >/dev/null; then
        # Close any attached agy-todo side pane first so it doesn't count as another pane.
        while IFS= read -r tp; do
          [ -n "$tp" ] && tmux kill-pane -t "$tp" 2>/dev/null || true
        done < <(tmux list-panes -s -t "$pane" -F '#{pane_id} #{@agy_todo_for}' 2>/dev/null | awk -v p="$pane" '$2 == p {print $1}')
        s=$(tmux display -p -t "$pane" "#{session_id}") || exit 0
        if [ "$(tmux list-panes -s -t "$s" | wc -l)" -le 1 ]; then
          tmux detach-client -s "$s" -E "exit 42"
          wait_agy
          tmux kill-session -t "$s"
        else
          wait_agy
          tmux kill-pane -t "$pane"
        fi
      elif [ -n "$leader" ]; then
        sleep 0.05   # let SIGTERM land and agy tear down its TUI (~1-2ms); agy catches SIGHUP and finishes LS/MCP shutdown in background
        kill -HUP "$leader"
      fi
    ' _ "$pid" "$leader" "${TMUX_PANE:-}" 3>&1 </dev/null >/dev/null 2>&1
  )
  read -r -t 2 _ <&3
  exec 3<&-
fi

kill -TERM "$pid"
sleep 2
printf '{"terminationBehavior":"terminate"}\n'
exit 0
