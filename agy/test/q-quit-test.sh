#!/usr/bin/env bash
# End-to-end tests for agy's q-quit.sh, using a throwaway agy in its own tmux
# session / pty, so this is safe to run from inside an agy session.
#
#   test/q-quit-test.sh [trusted dir, default ~/dev]
#
# 1. non-q payload: hook prints {} and exits 0 without killing anything
# 2. tmux, single pane: typing q must detach client with exit 42 and kill the session
# 3. tmux, two panes: typing q must kill only agy's pane, leaving the session alive
# 4. no tmux (pty): typing q must quit agy and the shell behind it (SIGHUP)
set -u
dir=${1:-$HOME/dev}
s=agy-qq-test-$$
tmux() { command tmux -L "$s" -f /dev/null "$@"; }
trap 'tmux kill-server 2>/dev/null || true' EXIT
fail=0
ok()  { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; fail=1; }

# --- 1: non-q passthrough --------------------------------------------------
out=$(printf '{"lastUserInput":"hello"}\n' | bash "$HOME/.gemini/config/hooks/q-quit.sh")
rc=$?
if [ "$rc" = 0 ] && [ "$out" = "{}" ]; then
  ok "non-q payload: returned {} (exit 0)"
else
  bad "non-q payload: rc=$rc out=[$out] (want rc=0 out={})"
fi

# --- 2: tmux, single pane --------------------------------------------------
env -u TMUX tmux -L "$s" -f /dev/null new-session -d -s "$s" -c "$dir" "zsh -ic agy; exec zsh"
( sleep 6; tmux send-keys -t "$s" q; sleep 0.3; tmux send-keys -t "$s" Enter ) &
env -u TMUX TERM=xterm-256color timeout 20 script -qec "tmux -L $s -f /dev/null attach-session -t $s" /dev/null </dev/null >/dev/null; rc=$?
wait
[ "$rc" = 42 ] && ok "tmux single pane: client exited 42" || bad "tmux single pane: client exited $rc (want 42)"
for _ in $(seq 60); do tmux has-session -t "$s" 2>/dev/null || break; sleep 0.1; done
if tmux has-session -t "$s" 2>/dev/null; then
  bad "tmux single pane: session survived 6s"
  tmux kill-session -t "$s"
else
  ok "tmux single pane: session killed"
fi

# --- 3: tmux, two panes ----------------------------------------------------
env -u TMUX tmux -L "$s" -f /dev/null new-session -d -s "$s" -c "$dir" "zsh -ic agy; exec zsh"
pane1=$(tmux display-message -p -t "$s" '#{pane_id}')
tmux split-window -t "$s" -c "$dir" "exec sleep 60"
sleep 6
tmux send-keys -t "$pane1" q
sleep 0.3
tmux send-keys -t "$pane1" Enter
for _ in $(seq 60); do
  [ "$(tmux list-panes -s -t "$s" 2>/dev/null | wc -l)" -le 1 ] && break
  sleep 0.1
done
panes=$(tmux list-panes -s -t "$s" 2>/dev/null | wc -l)
if tmux has-session -t "$s" 2>/dev/null && [ "$panes" -eq 1 ]; then
  ok "tmux two panes: agy pane killed, sibling pane survived"
else
  bad "tmux two panes: expected 1 remaining pane, got $panes"
fi
tmux kill-server 2>/dev/null

# --- 4: no tmux (pty) ------------------------------------------------------
python3 - "$dir" <<'PY' && ok "pty: agy and shell exited" || bad "pty: shell still alive"
import os, pty, select, sys, time
pid, fd = pty.fork()
if pid == 0:
    os.chdir(sys.argv[1])
    for v in ('TMUX', 'TMUX_PANE', 'CLAUDECODE'): os.environ.pop(v, None)
    os.environ['TERM'] = 'xterm-256color'
    os.execvp('zsh', ['zsh', '-i'])
def drain(t):
    end = time.time() + t
    while time.time() < end:
        if select.select([fd], [], [], 0.2)[0]:
            try: os.read(fd, 65536)
            except OSError: return
drain(2); os.write(fd, b'agy\r'); drain(6)
os.write(fd, b'q'); drain(0.3); os.write(fd, b'\r'); drain(4)
if os.waitpid(pid, os.WNOHANG)[0]: sys.exit(0)
os.kill(pid, 9); sys.exit(1)
PY

exit $fail
