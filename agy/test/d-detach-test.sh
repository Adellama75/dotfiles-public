#!/usr/bin/env bash
# End-to-end tests for agy's d-detach.sh, using a throwaway agy in its own private
# tmux server, so this is safe to run from inside an active agy session.
#
#   test/d-detach-test.sh [trusted dir, default ~/dev]
#
# 1. non-matching payloads (normal text, sentences, uppercase D, invocationNum>=1,
#    subagent rootConversationId!=conversationId) return {} (exit 0)
# 2. tmux + live agy: typing `d` and `detach` each detach the attached
#    tmux client immediately (rc 0) while keeping the session and agy alive.
set -u
dir=${1:-$HOME/dev}
s=agy-dd-test-$$
tmux() { command tmux -L "$s" -f /dev/null "$@"; }
trap 'tmux kill-server 2>/dev/null || true' EXIT
fail=0
ok()  { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; fail=1; }

hook="$HOME/.gemini/config/hooks/d-detach.sh"

# --- 1: non-matching / guarded passthrough -----------------------------------
check_pass() {
  local label=$1 payload=$2 out rc
  out=$(printf '%s\n' "$payload" | bash "$hook")
  rc=$?
  if [ "$rc" = 0 ] && [ "$out" = "{}" ]; then
    ok "passthrough ($label): {}"
  else
    bad "passthrough ($label): rc=$rc out=[$out] (want rc=0 out={})"
  fi
}

check_pass "normal text" '{"lastUserInput":"hello","invocationNum":0}'
check_pass "sentence starting with detach" '{"lastUserInput":"detach the disk","invocationNum":0}'
check_pass "sentence starting with d" '{"lastUserInput":"d is the derivative","invocationNum":0}'
check_pass "uppercase D" '{"lastUserInput":"D","invocationNum":0}'
check_pass "spaced letters" '{"lastUserInput":"d e t a c h","invocationNum":0}'
check_pass "follow-up invocationNum=1" '{"lastUserInput":"d","invocationNum":1}'
check_pass "subagent" '{"lastUserInput":"detach","invocationNum":0,"conversationId":"sub-1","rootConversationId":"root-1"}'

# Also check bash -n across all three d-detach hooks
for f in \
  "$HOME/dotfiles-public/agy/.gemini/config/hooks/d-detach.sh" \
  "$HOME/dotfiles-public/claude/.claude/hooks/d-detach.sh" \
  "$HOME/dotfiles-public/codex/.codex/hooks/d-detach.sh"; do
  if bash -n "$f"; then ok "syntax: $(basename "$(dirname "$(dirname "$f")")")/d-detach.sh"
  else bad "syntax: $f"; fi
done

# --- 2: live agy inside private tmux server ----------------------------------
env -u TMUX -u TMUX_PANE tmux -L "$s" -f /dev/null new-session -d -s "$s" -c "$dir" "agy; exec sleep 60"

# Wait for agy to finish initial startup inside the pane
sleep 7

test_trigger() {
  local trig=$1 rc
  (
    sleep 1
    tmux send-keys -t "$s" -l "$trig"
    sleep 0.2
    tmux send-keys -t "$s" Enter
  ) &
  local sender=$!
  env -u TMUX -u TMUX_PANE TERM=xterm-256color timeout 15 \
    script -qec "tmux -L $s -f /dev/null attach-session -t $s" /dev/null </dev/null >/dev/null
  rc=$?
  wait "$sender" 2>/dev/null || true

  if [ "$rc" = 0 ]; then
    ok "tmux trigger '$trig': client detached cleanly (rc 0)"
  else
    bad "tmux trigger '$trig': client exited $rc (want 0)"
  fi

  if tmux has-session -t "$s" 2>/dev/null; then
    local pane_pid
    pane_pid=$(tmux display-message -p -t "$s" '#{pane_pid}' 2>/dev/null || true)
    if [ -n "$pane_pid" ] && ( [ "$(ps -o comm= -p "$pane_pid" 2>/dev/null)" = agy ] || pgrep -P "$pane_pid" -x agy >/dev/null 2>&1 ); then
      ok "tmux trigger '$trig': session and agy still alive"
    else
      bad "tmux trigger '$trig': session alive but agy not found under pane_pid=$pane_pid"
    fi
    # Verify agy terminated the turn via hook with zero model calls (no PLANNER_RESPONSE)
    local agy_pid cid tpath
    agy_pid=$([ "$(ps -o comm= -p "$pane_pid" 2>/dev/null)" = agy ] && echo "$pane_pid" || pgrep -P "$pane_pid" -x agy | head -n1)
    cid=$(for f in /proc/"$agy_pid"/fd/*; do readlink "$f" 2>/dev/null || true; done | sed -nE 's#.*/presence/([0-9a-f-]+)\.lock$#\1#p' | head -n1)
    tpath="$HOME/.gemini/antigravity-cli/brain/$cid/.system_generated/logs/transcript.jsonl"
    if [ -n "$cid" ] && [ -f "$tpath" ] && grep -q '"SYSTEM_MESSAGE"' "$tpath" && ! grep -q '"PLANNER_RESPONSE"' "$tpath"; then
      ok "tmux trigger '$trig': zero model calls (terminated by hook)"
    else
      bad "tmux trigger '$trig': unexpected transcript state (cid=${cid:-none})"
    fi
  else
    bad "tmux trigger '$trig': session disappeared!"
  fi
}

test_trigger "d"
test_trigger "detach"

exit $fail
