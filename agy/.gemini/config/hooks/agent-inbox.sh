#!/usr/bin/env bash
# Antigravity CLI (agy) lifecycle hook (SessionStart, PreInvocation, Stop):
# - Registers this interactive agy session's pid + conversationId + cwd for DM discovery.
# - Drains any pending mailbox DMs queued before the live agy inbox daemon started.
# Always fails open with {} so agy is never blocked.
HOOK_PY="$HOME/dev/ai-tooling/agent_tooling/agy_hook.py"
if [ -f "$HOOK_PY" ]; then
  exec python3 -I "$HOOK_PY"
fi
cat >/dev/null
printf '{}\n'
