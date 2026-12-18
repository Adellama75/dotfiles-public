#!/usr/bin/env bash
# Antigravity CLI (agy) lifecycle hook (PreInvocation, Stop):
# - Registers this interactive agy session's pid + conversationId + cwd for DM discovery.
# - Drains any pending mailbox DMs queued before the live agy inbox daemon started.
# Always fails open with {} so agy is never blocked.
IFS= read -r -d '' input || true

# Fast-path bare "q", "d", "detach" in pure bash so quit/detach don't pay
# python3 startup (~35-100ms) before q-quit.sh / d-detach.sh run.
if [[ $input =~ \"lastUserInput\"[[:space:]]*:[[:space:]]*\"[[:space:]]*(q|d|detach)[[:space:]]*\" ]] \
   && [[ ! $input =~ \"hookEventName\"[[:space:]]*:[[:space:]]*\"Stop\" ]]; then
  printf '{}\n'
  exit 0
fi

HOOK_PY="$HOME/dev/ai-tooling/agent_tooling/agy_hook.py"
if [ -f "$HOOK_PY" ]; then
  exec python3 -I "$HOOK_PY" <<<"$input"
fi
printf '{}\n'
