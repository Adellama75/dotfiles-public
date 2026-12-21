#!/usr/bin/env bash
# End-to-end tests for Codex's q-quit.sh (and one for d-detach.sh), each with a throwaway codex in
# its own tmux server / pty, never your real sessions or your real daemon.
#
# Codex runs hooks in two different places (see .codex/hooks/tui-find.sh), so both are covered:
#
# embedded (isolated CODEX_HOME, --dangerously-bypass-hook-trust: the hook is a child of the TUI)
#   1. non-q payload: hook exits 0 without killing anything
#   2. tmux, single pane: q detaches the client with exit 42 and kills the session
#   3. tmux, two panes: q kills only codex's pane
#   4. no tmux (pty): q quits codex and the shell behind it (SIGHUP)
# shared daemon (a second daemon under a fake HOME: the hook is a child of the daemon)
#   5. tmux, single pane: same as 2
#   6. two codex windows, the other idle: q closes only the one it was typed into
#   7. two windows in the same directory, both just typed into: q closes neither and says why
#   8. as 7 but in different directories: the session's cwd settles it
#   9. no tmux (pty): same as 4
#  10. d-detach: d detaches the tmux client and leaves codex running
# fast proxy (codex-fast-proxy.py in front of the throwaway daemon)
#  11. proxy tmux single pane: q detaches with exit 42, kills session, and finishes fast (<0.5s)
#  12. proxy tmux two panes: q kills only codex's pane
#  13. proxy two fresh windows in same cwd: SO_PEERCRED closes only the window q was typed into
#  14. proxy pty (no tmux): q quits codex and the shell behind it quickly (<0.5s)
#  15. proxy d-detach + follow-up q: d detaches cleanly, codex stays alive and still quits on q
#  16. proxy zero-downtime SIGUSR1 upgrade: existing TUI stays alive and quits on q while new proxy serves new TUIs
#
# Usage: [CODEX_HOOKS_DIR=dir] q-quit-test.sh [trusted-dir]
#        (trusted-dir defaults to ~/dev; the hooks tested are the stowed ones unless CODEX_HOOKS_DIR is set)
# Needs tmux, script, python3, jq, ss. Takes about 2 minutes (case 6 waits for a pty to go idle).
#
# Two things this script is careful about, both learnt the hard way (2026-12-20):
# - check_for_update_on_startup = false. A fresh CODEX_HOME shows "Update available" on its second
#   launch, Enter picks "Update now", and the test then killed npm halfway through replacing codex.
# - keys are only typed once the composer is on screen, so they can't land in some other dialog.
set -u
dir=$(realpath "${1:-$HOME/dev}")
s=codex-qq-test-$$
o=other-qq-test-$$   # the second window's session in 6-8. Not "${s}b": tmux matches -t by prefix, so
                     # once $s was gone every check on it would have landed on that one instead.
CX=$(command -v codex) || { echo "codex not found"; exit 1; }
hooks=${CODEX_HOOKS_DIR:-$HOME/.codex/hooks}   # set CODEX_HOOKS_DIR to test a copy that isn't stowed yet
tmp=$(mktemp -d /tmp/codex-qq-test-XXXXXX)
# A second cwd for case 8. Not ~: codex reads <cwd>/.codex/hooks.json as project hooks, and in ~ that is
# the real hooks file, untrusted under the fake HOME ("Hooks need review").
dir2=$tmp/cwd2; mkdir -p "$dir2"
# The fake HOME lives outside /tmp (codex treats a CODEX_HOME under /tmp specially).
mkdir -p "$HOME/.cache"
fh=$(mktemp -d "$HOME/.cache/codex-qq-test-XXXXXX")

tmux() { command tmux -L "$s" -f /dev/null "$@"; }
cleanup() {
  tmux kill-server 2>/dev/null
  python3 "$hooks/codex-fast-proxy.py" --stop --codex-home "$fh/.codex" >/dev/null 2>&1 || true
  if [ -d "$fh/.codex/app-server-daemon" ]; then
    HOME=$fh timeout 30 "$CX" app-server daemon stop >/dev/null 2>&1
    # the daemon's updater loop outlives `daemon stop`
    for p in $(pgrep -f "${fh:0:1}[${fh:1:1}]${fh:2}/" 2>/dev/null); do kill "$p" 2>/dev/null; done
  fi
  rm -rf "$tmp" "$fh"
}
trap cleanup EXIT
fail=0
ok()  { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; fail=1; }

# --- embedded setup: isolated CODEX_HOME -------------------------------------
mkdir -p "$tmp/home"
[ -f "$HOME/.codex/auth.json" ] && ln -s "$HOME/.codex/auth.json" "$tmp/home/auth.json"
cat > "$tmp/home/config.toml" <<EOF
check_for_update_on_startup = false

[projects."$dir"]
trust_level = "trusted"
EOF
cat > "$tmp/home/hooks.json" <<EOF
{"hooks": {"UserPromptSubmit": [
  {"hooks": [{"type": "command", "command": "bash $hooks/q-quit.sh", "timeout": 5}]}
]}}
EOF
EMBEDDED="CODEX_HOME=$tmp/home $CX --no-daemon --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust"

# --- daemon setup: fake HOME --------------------------------------------------
# Under the daemon there is no per-run trust bypass (that flag is what forces embedded mode), so the
# hooks must be trusted in config.toml. The trusted hash covers the hook definition (command + timeout),
# not the script or the machine, so the hashes of the real ~/.codex/config.toml apply to the same
# definitions under a fake HOME, where `~/.codex/hooks/...` resolves to links to the real scripts.
mkdir -p "$fh/.codex/hooks"
[ -f "$HOME/.codex/auth.json" ] && ln -s "$HOME/.codex/auth.json" "$fh/.codex/auth.json"
for h in q-quit.sh d-detach.sh; do ln -s "$hooks/$h" "$fh/.codex/hooks/$h"; done
cat > "$fh/.codex/config.toml" <<EOF
check_for_update_on_startup = false

[projects."$dir"]
trust_level = "trusted"

[projects."$dir2"]
trust_level = "trusted"

[hooks.state."$fh/.codex/hooks.json:user_prompt_submit:0:0"]
trusted_hash = "sha256:a2c7079102bfe7b818a795038740821bd7c4a3f780df6e06c3e254e6cb6247b8"

[hooks.state."$fh/.codex/hooks.json:user_prompt_submit:1:0"]
trusted_hash = "sha256:f720f1f3a5bc3cdd5ea9631ae9e94ec60a27aedd99444c53dc8d3083370c371e"
EOF
cat > "$fh/.codex/hooks.json" <<'EOF'
{"hooks": {"UserPromptSubmit": [
  {"hooks": [{"type": "command", "command": "bash ~/.codex/hooks/q-quit.sh", "timeout": 5}]},
  {"hooks": [{"type": "command", "command": "bash ~/.codex/hooks/d-detach.sh", "timeout": 5}]}
]}}
EOF
DAEMON="env -u CODEX_HOME HOME=$fh $CX --dangerously-bypass-approvals-and-sandbox"

# --- helpers ------------------------------------------------------------------
ready() {   # target: wait for the composer
  for _ in $(seq 60); do
    if tmux capture-pane -t "$1" -p 2>/dev/null | grep -q 'Ask Codex to do anything'; then sleep 0.7; return 0; fi
    sleep 0.3
  done
  return 1
}
submit() {  # target text: type it and press Enter, but only into a codex composer
  ready "$1" || { echo "      (no composer in $1, not typing; screen was:)"; tmux capture-pane -t "$1" -p 2>/dev/null | grep -v '^$' | tail -8 | sed 's/^/      | /'; return 1; }
  tmux send-keys -t "$1" "$2"; sleep 0.3; tmux send-keys -t "$1" Enter
}
new() {     # session cwd command...: start a detached session running the command, then a shell
  local name=$1 cwd=$2; shift 2
  env -u TMUX -u TMUX_PANE tmux -L "$s" -f /dev/null new-session -d -s "$name" -x 100 -y 30 -c "$cwd" "$*; exec zsh -f"
}
attach() {  # session: attach a client on its own pty and wait for it to exit; prints the client's exit code
  # stdin must stay open: at EOF `script` types ctrl-D into the session, and a codex that is a daemon
  # client takes one ctrl-D on an empty composer as "disconnect" and is gone before q is typed.
  env -u TMUX -u TMUX_PANE TERM=xterm-256color timeout 30 script -qec "tmux -L $s -f /dev/null attach-session -t $1" /dev/null < <(sleep 40) >/dev/null
  echo $?
}
screen() {  # session: show what is on it, for a failed case
  tmux capture-pane -t "$1" -p 2>/dev/null | grep -v '^$' | tail -8 | sed 's/^/      | /'
}
gone() {    # session: wait up to 6 s for it to disappear
  for _ in $(seq 60); do tmux has-session -t "$1" 2>/dev/null || return 0; sleep 0.1; done
  return 1
}
tui_pid() {  # session: pid of the codex TUI on its pane, empty if the session or codex is gone
  local tty; tty=$(tmux display-message -p -t "$1" '#{pane_tty}' 2>/dev/null) || return 0
  [ -n "$tty" ] && pgrep -x codex -t "${tty#/dev/}" | head -1
}
is_client() {   # tui-pid daemon-pid: is the TUI on the other end of one of the daemon's sockets?
  ss -xpH 2>/dev/null | awk -v d="pid=$2," -v c="pid=$1," 'index($0, d) { peer[$8] = 1 } index($0, c) { mine[$6] = 1 } END { for (i in mine) if (i in peer) exit 0; exit 1 }'
}

# --- 1: non-q passthrough ----------------------------------------------------
out=$(printf '{"prompt":"hello"}\n' | bash "$hooks/q-quit.sh"); rc=$?
if [ "$rc" = 0 ] && [ -z "$out" ]; then ok "non-q payload: exited 0 cleanly"; else bad "non-q payload: rc=$rc out=[$out]"; fi

# --- 2: embedded, tmux, single pane -------------------------------------------
new "$s" "$dir" "$EMBEDDED"
( submit "$s" q ) &
rc=$(attach "$s"); wait
[ "$rc" = 42 ] && ok "embedded, single pane: client exited 42" || bad "embedded, single pane: client exited $rc (want 42)"
gone "$s" && ok "embedded, single pane: session killed" || { bad "embedded, single pane: session survived 6s"; tmux kill-session -t "$s"; }

# --- 3: embedded, tmux, two panes ---------------------------------------------
new "$s" "$dir" "$EMBEDDED"
pane1=$(tmux display-message -p -t "$s" '#{pane_id}')
tmux split-window -t "$s" -c "$dir" "exec sleep 60"
submit "$pane1" q
for _ in $(seq 60); do [ "$(tmux list-panes -s -t "$s" 2>/dev/null | wc -l)" -le 1 ] && break; sleep 0.1; done
panes=$(tmux list-panes -s -t "$s" 2>/dev/null | wc -l)
if tmux has-session -t "$s" 2>/dev/null && [ "$panes" -eq 1 ]; then
  ok "embedded, two panes: codex pane killed, sibling pane survived"
else
  bad "embedded, two panes: expected 1 remaining pane, got $panes"
fi
tmux kill-server 2>/dev/null

# --- pty helper for 4 and 9 -----------------------------------------------------
pty_case() {  # command line to type into an interactive zsh
  python3 - "$dir" "$1" <<'PY'
import fcntl, os, pty, select, struct, sys, termios, time
pid, fd = pty.fork()
if pid == 0:
    os.chdir(sys.argv[1])
    for v in ('TMUX', 'TMUX_PANE', 'CLAUDECODE', 'CODEX_HOME'): os.environ.pop(v, None)
    os.environ['TERM'] = 'xterm-256color'
    os.execvp('zsh', ['zsh', '-i'])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 100, 0, 0))   # a 0x0 pty draws no text
def stop(rc):
    os.close(fd)                      # hangs up whatever is still on the pty
    try: os.kill(pid, 9)
    except OSError: pass
    sys.exit(rc)
def drain(t, until=None):
    end, buf = time.time() + t, b""
    while time.time() < end:
        if select.select([fd], [], [], 0.2)[0]:
            try:
                chunk = os.read(fd, 65536)
            except OSError:
                break
            if not chunk: break
            buf += chunk
            if until and until in buf: time.sleep(0.7); break
    return buf
drain(2)
os.write(fd, sys.argv[2].encode() + b'\r')
if b'Ask Codex' not in drain(20, b'Ask Codex'):
    print("      (no composer, not typing)"); stop(2)
os.write(fd, b'q'); drain(0.3); os.write(fd, b'\r'); drain(5)
if os.waitpid(pid, os.WNOHANG)[0]: sys.exit(0)
stop(1)
PY
}

# --- 4: embedded, no tmux (pty) ---------------------------------------------------
pty_case "$EMBEDDED" && ok "embedded, pty: codex and shell exited" || bad "embedded, pty: shell still alive"

# --- daemon cases -------------------------------------------------------------------
command -v ss >/dev/null || { echo "SKIP  daemon cases: ss not installed (the hook needs it too)"; exit $fail; }
env -u CODEX_HOME HOME="$fh" timeout 120 "$CX" app-server daemon start >/dev/null 2>&1
dpid=$(jq -r .pid "$fh/.codex/app-server-daemon/daemon.pid" 2>/dev/null)
if ! kill -0 "${dpid:-0}" 2>/dev/null; then echo "SKIP  daemon cases: could not start a throwaway daemon"; exit 1; fi

# --- 5: daemon, tmux, single pane -------------------------------------------------
new "$s" "$dir" "$DAEMON"
ready "$s"
if is_client "$(tui_pid "$s")" "$dpid"; then
  ok "daemon: the TUI is a client of the throwaway daemon"
else
  bad "daemon: the TUI did not attach to the daemon (this codex may run hooks itself); cases 5-10 then only repeat 2-4"
fi
( submit "$s" q ) &
rc=$(attach "$s"); wait
[ "$rc" = 42 ] && ok "daemon, single pane: client exited 42" || { bad "daemon, single pane: client exited $rc (want 42)"; screen "$s"; }
gone "$s" && ok "daemon, single pane: session killed" || { bad "daemon, single pane: session survived 6s"; tmux kill-session -t "$s"; }

# --- 6: daemon, two windows, the other one idle ---------------------------------------
new "$o" "$dir" "$DAEMON"; ready "$o"
new "$s" "$dir" "$DAEMON"; ready "$s"
btty=$(tmux display-message -p -t "$o" '#{pane_tty}')
# idle = the other window's pty was last read two 8 s buckets ago (see tui-find.sh)
for _ in $(seq 40); do (( $(stat -c %X "$btty") < ($(date +%s) / 8 - 1) * 8 )) && break; sleep 1; done
submit "$s" q
if gone "$s" && tmux has-session -t "$o" 2>/dev/null && [ -n "$(tui_pid "$o")" ]; then
  ok "daemon, other window idle: only the window q was typed into closed"
else
  bad "daemon, other window idle: q-window gone=$(tmux has-session -t "$s" 2>/dev/null && echo no || echo yes), other codex pid=[$(tui_pid "$o")]"
  screen "$s"; tmux kill-session -t "$s" 2>/dev/null
fi

# --- 7: daemon, two windows, same cwd, both just typed into -----------------------------
new "$s" "$dir" "$DAEMON"; ready "$s"
tmux send-keys -t "$o" x
submit "$s" q
sleep 3
if tmux capture-pane -t "$s" -p -J | grep -q 'unclear which one' && [ -n "$(tui_pid "$s")" ] && [ -n "$(tui_pid "$o")" ]; then
  ok "daemon, two fresh windows in one cwd: nothing closed, and it says why"
else
  bad "daemon, two fresh windows in one cwd: codex pids [$(tui_pid "$s" 2>/dev/null)] [$(tui_pid "$o" 2>/dev/null)]"
  tmux capture-pane -t "$s" -p 2>/dev/null | grep -v '^$' | tail -6 | sed 's/^/      | /'
fi
tmux kill-session -t "$s" 2>/dev/null

# --- 8: daemon, two fresh windows, different cwd ----------------------------------------
new "$s" "$dir2" "$DAEMON"; ready "$s"
tmux send-keys -t "$o" y
submit "$s" q
if gone "$s" && [ -n "$(tui_pid "$o")" ]; then
  ok "daemon, two fresh windows in different cwds: only the window q was typed into closed"
else
  bad "daemon, two fresh windows in different cwds: q-window gone=$(tmux has-session -t "$s" 2>/dev/null && echo no || echo yes), other codex pid=[$(tui_pid "$o" 2>/dev/null)]"
fi
tmux kill-server 2>/dev/null

# --- 9: daemon, no tmux (pty) -----------------------------------------------------------
pty_case "$DAEMON" && ok "daemon, pty: codex and shell exited" || bad "daemon, pty: shell still alive"

# --- 10: daemon, d-detach ---------------------------------------------------------------
new "$s" "$dir" "$DAEMON"
( submit "$s" d ) &
rc=$(attach "$s"); wait
if [ "$rc" = 0 ] && tmux has-session -t "$s" 2>/dev/null && [ -n "$(tui_pid "$s")" ]; then
  ok "daemon, d-detach: client detached, codex still running"
else
  bad "daemon, d-detach: client rc=$rc (want 0), codex pid=[$(tui_pid "$s" 2>/dev/null)]"
fi
tmux kill-server 2>/dev/null

# --- fast proxy cases (11-16) -------------------------------------------------
if [ -r "$hooks/codex-fast-proxy.py" ]; then
  psock=$(env -u CODEX_HOME HOME="$fh" python3 "$hooks/codex-fast-proxy.py" --ensure --codex-bin "$CX")
  if [ -z "$psock" ] || [ ! -S "$psock" ]; then
    bad "proxy: --ensure failed to create socket (got [$psock])"
  else
    PROXY="env -u CODEX_HOME HOME=$fh $CX --remote=unix://$psock --dangerously-bypass-approvals-and-sandbox"

    # --- 11: proxy, tmux, single pane + speed check ---------------------------
    new "$s" "$dir" "$PROXY"
    ready "$s"
    (
      for _ in $(seq 50); do [ -n "$(tmux list-clients -t "$s" 2>/dev/null)" ] && break; sleep 0.05; done
      tmux send-keys -t "$s" q; sleep 0.1
      python3 -c 'import time; print(time.monotonic())' > "$tmp/t0"
      tmux send-keys -t "$s" Enter
    ) &
    rc=$(attach "$s"); t1=$(python3 -c 'import time; print(time.monotonic())'); wait
    dt_ms=$(python3 -c "print(int(($t1 - float(open('$tmp/t0').read())) * 1000))")
    [ "$rc" = 42 ] && ok "proxy, single pane: client exited 42 (${dt_ms}ms)" || { bad "proxy, single pane: client exited $rc (want 42)"; screen "$s"; }
    [ "$dt_ms" -lt 600 ] && ok "proxy, single pane: fast (<600ms: ${dt_ms}ms)" || bad "proxy, single pane: too slow (${dt_ms}ms)"
    gone "$s" && ok "proxy, single pane: session killed" || { bad "proxy, single pane: session survived 6s"; tmux kill-session -t "$s"; }

    # --- 12: proxy, tmux, two panes -------------------------------------------
    new "$s" "$dir" "$PROXY"
    pane1=$(tmux display-message -p -t "$s" '#{pane_id}')
    tmux split-window -t "$s" -c "$dir" "exec sleep 60"
    submit "$pane1" q
    for _ in $(seq 60); do [ "$(tmux list-panes -s -t "$s" 2>/dev/null | wc -l)" -le 1 ] && break; sleep 0.05; done
    panes=$(tmux list-panes -s -t "$s" 2>/dev/null | wc -l)
    if tmux has-session -t "$s" 2>/dev/null && [ "$panes" -eq 1 ]; then
      ok "proxy, two panes: codex pane killed, sibling pane survived"
    else
      bad "proxy, two panes: expected 1 remaining pane, got $panes"
    fi
    tmux kill-server 2>/dev/null

    # --- 13: proxy, two fresh windows in SAME cwd (no ambiguity!) -------------
    new "$o" "$dir" "$PROXY"; ready "$o"
    new "$s" "$dir" "$PROXY"; ready "$s"
    tmux send-keys -t "$o" x
    submit "$s" q
    if gone "$s" && tmux has-session -t "$o" 2>/dev/null && [ -n "$(tui_pid "$o")" ]; then
      ok "proxy, two fresh windows in same cwd: SO_PEERCRED closed only the right window"
    else
      bad "proxy, two fresh windows in same cwd: s_alive=$(tmux has-session -t "$s" 2>/dev/null && echo yes || echo no), o_pid=[$(tui_pid "$o")]"
    fi
    tmux kill-server 2>/dev/null

    # --- 14: proxy, no tmux (pty) + speed check -------------------------------
    python3 - "$dir" "$PROXY" <<'PY' && ok "proxy, pty: codex and shell exited fast" || bad "proxy, pty: failed or too slow"
import fcntl, os, pty, select, struct, sys, termios, time
pid, fd = pty.fork()
if pid == 0:
    os.chdir(sys.argv[1])
    for v in ('TMUX', 'TMUX_PANE', 'CLAUDECODE', 'CODEX_HOME'): os.environ.pop(v, None)
    os.environ['TERM'] = 'xterm-256color'
    os.execvp('zsh', ['zsh', '-f', '-i'])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 100, 0, 0))
def stop(rc):
    os.close(fd)
    try: os.kill(pid, 9)
    except OSError: pass
    sys.exit(rc)
def drain(t, until=None):
    end, buf = time.time() + t, b""
    while time.time() < end:
        if select.select([fd], [], [], 0.05)[0]:
            try: chunk = os.read(fd, 65536)
            except OSError: break
            if not chunk: break
            buf += chunk
            if until and until in buf: time.sleep(0.5); break
    return buf
drain(1)
os.write(fd, sys.argv[2].encode() + b'\r')
if b'Ask Codex' not in drain(20, b'Ask Codex'):
    print("      (no composer)"); stop(2)
os.write(fd, b'q'); drain(0.2)
t0 = time.monotonic()
os.write(fd, b'\r')
while time.monotonic() - t0 < 5:
    if os.waitpid(pid, os.WNOHANG)[0]:
        ms = (time.monotonic() - t0) * 1000
        print(f"      (proxy pty exit: {ms:.1f}ms)")
        stop(0 if ms < 500 else 1)
    if select.select([fd], [], [], 0.005)[0]:
        try: os.read(fd, 65536)
        except OSError: pass
stop(1)
PY

    # --- 15: proxy, d-detach + follow-up q ------------------------------------
    new "$s" "$dir" "$PROXY"
    ( submit "$s" d ) &
    rc=$(attach "$s"); wait
    if [ "$rc" = 0 ] && tmux has-session -t "$s" 2>/dev/null && [ -n "$(tui_pid "$s")" ]; then
      ok "proxy, d-detach: client detached, codex still running"
    else
      bad "proxy, d-detach: client rc=$rc (want 0), codex pid=[$(tui_pid "$s" 2>/dev/null)]"
    fi
    submit "$s" q
    gone "$s" && ok "proxy, q after d-detach: session cleanly closed" || { bad "proxy, q after d-detach: survived"; tmux kill-session -t "$s"; }
    tmux kill-server 2>/dev/null

    # --- 16: proxy, zero-downtime SIGUSR1 upgrade -----------------------------
    new "$o" "$dir" "$PROXY"; ready "$o"
    old_ppid=$(awk -F= '$1=="pid"{print $2}' "$fh/.codex/app-server-control/fast-proxy.state" 2>/dev/null)
    kill -USR1 "$old_ppid" 2>/dev/null
    for _ in $(seq 50); do [ ! -e "$psock" ] && break; sleep 0.02; done
    psock2=$(env -u CODEX_HOME HOME="$fh" python3 "$hooks/codex-fast-proxy.py" --ensure --codex-bin "$CX")
    new_ppid=$(awk -F= '$1=="pid"{print $2}' "$fh/.codex/app-server-control/fast-proxy.state" 2>/dev/null)
    new "$s" "$dir" "$PROXY"; ready "$s"
    if [ -n "$old_ppid" ] && [ -n "$new_ppid" ] && [ "$old_ppid" != "$new_ppid" ] && [ -n "$(tui_pid "$o")" ] && [ -n "$(tui_pid "$s")" ]; then
      submit "$o" q
      submit "$s" q
      if gone "$o" && gone "$s"; then
        ok "proxy, zero-downtime upgrade: old ($old_ppid) and new ($new_ppid) both closed cleanly"
      else
        bad "proxy, zero-downtime upgrade: o/s did not close"
      fi
    else
      bad "proxy, zero-downtime upgrade: old=[$old_ppid] new=[$new_ppid] o_tui=[$(tui_pid "$o")] s_tui=[$(tui_pid "$s")]"
    fi
    tmux kill-server 2>/dev/null
  fi
fi

exit $fail
