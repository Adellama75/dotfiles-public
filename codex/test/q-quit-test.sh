#!/usr/bin/env bash
# End-to-end tests for Codex's q-quit.sh, using an isolated CODEX_HOME and
# throwaway codex in its own tmux session / pty.
#
# 1. non-q payload: hook exits 0 without killing anything
# 2. tmux, single pane: typing q must detach client with exit 42 and kill the session
# 3. tmux, two panes: typing q must kill only codex's pane, leaving the session alive
# 4. no tmux (pty): typing q must quit codex and the shell behind it (SIGHUP)
set -u
dir=${1:-$HOME/dev}
s=codex-qq-test-$$
tmp=$(mktemp -d /tmp/codex-qq-test-XXXXXX)
mkdir -p "$tmp/home"
[ -f "$HOME/.codex/auth.json" ] && ln -s "$HOME/.codex/auth.json" "$tmp/home/auth.json"
cat > "$tmp/home/config.toml" <<EOF
[projects."$dir"]
trust_level = "trusted"
EOF
cat > "$tmp/home/hooks.json" <<EOF
{
  "hooks": {
    "UserPromptSubmit": [
      {
        "hooks": [
          {"type": "command", "command": "bash $HOME/.codex/hooks/q-quit.sh", "timeout": 5}
        ]
      }
    ]
  }
}
EOF
tmux() { command tmux -L "$s" -f /dev/null "$@"; }
trap 'tmux kill-server 2>/dev/null || true; rm -rf "$tmp"' EXIT
fail=0
ok()  { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; fail=1; }

CODEX_CMD="CODEX_HOME=$tmp/home codex --no-daemon --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust"

# --- 1: non-q passthrough --------------------------------------------------
out=$(printf '{"prompt":"hello"}\n' | bash "$HOME/.codex/hooks/q-quit.sh")
rc=$?
if [ "$rc" = 0 ] && [ -z "$out" ]; then
  ok "non-q payload: exited 0 cleanly"
else
  bad "non-q payload: rc=$rc out=[$out]"
fi

wait_codex_tui() {
  local target="$1"
  for _ in $(seq 40); do
    if tmux capture-pane -t "$target" -p 2>/dev/null | grep -q 'Ask Codex to do anything'; then
      sleep 0.5
      return 0
    fi
    sleep 0.3
  done
  sleep 1
}

# --- 2: tmux, single pane --------------------------------------------------
env -u TMUX tmux -L "$s" -f /dev/null new-session -d -s "$s" -x 100 -y 30 -c "$dir" "$CODEX_CMD; exec zsh"
( wait_codex_tui "$s"; tmux send-keys -t "$s" q; sleep 0.3; tmux send-keys -t "$s" Enter ) &
env -u TMUX TERM=xterm-256color timeout 25 script -qec "tmux -L $s -f /dev/null attach-session -t $s" /dev/null </dev/null >/dev/null; rc=$?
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
env -u TMUX tmux -L "$s" -f /dev/null new-session -d -s "$s" -x 100 -y 30 -c "$dir" "$CODEX_CMD; exec zsh"
pane1=$(tmux display-message -p -t "$s" '#{pane_id}')
tmux split-window -t "$s" -c "$dir" "exec sleep 60"
wait_codex_tui "$pane1"
tmux send-keys -t "$pane1" q
sleep 0.3
tmux send-keys -t "$pane1" Enter
for _ in $(seq 60); do
  [ "$(tmux list-panes -s -t "$s" 2>/dev/null | wc -l)" -le 1 ] && break
  sleep 0.1
done
panes=$(tmux list-panes -s -t "$s" 2>/dev/null | wc -l)
if tmux has-session -t "$s" 2>/dev/null && [ "$panes" -eq 1 ]; then
  ok "tmux two panes: codex pane killed, sibling pane survived"
else
  bad "tmux two panes: expected 1 remaining pane, got $panes"
fi
tmux kill-server 2>/dev/null

# --- 4: no tmux (pty) ------------------------------------------------------
python3 - "$dir" "$tmp/home" <<'PY' && ok "pty: codex and shell exited" || bad "pty: shell still alive"
import os, pty, select, sys, time
pid, fd = pty.fork()
if pid == 0:
    os.chdir(sys.argv[1])
    for v in ('TMUX', 'TMUX_PANE', 'CLAUDECODE'): os.environ.pop(v, None)
    os.environ['TERM'] = 'xterm-256color'
    os.environ['CODEX_HOME'] = sys.argv[2]
    os.execvp('zsh', ['zsh', '-i'])
def drain(t):
    end = time.time() + t
    buf = b""
    while time.time() < end:
        if select.select([fd], [], [], 0.2)[0]:
            try:
                chunk = os.read(fd, 65536)
                if not chunk: break
                buf += chunk
            except OSError:
                break
    return buf
drain(2)
os.write(fd, b'codex --no-daemon --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust\r')
drain(6)
os.write(fd, b'q'); drain(0.3); os.write(fd, b'\r'); drain(5)
if os.waitpid(pid, os.WNOHANG)[0]: sys.exit(0)
os.kill(pid, 9); sys.exit(1)
PY

exit $fail
