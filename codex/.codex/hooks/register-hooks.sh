#!/usr/bin/env bash
# Register Codex hooks from this directory into ~/.codex/hooks.json idempotently.
# Preserves any existing hooks (e.g. PreToolUse install-guard.sh).
set -euo pipefail

hooks_file="$HOME/.codex/hooks.json"
mkdir -p "$(dirname "$hooks_file")"
[[ -s $hooks_file ]] || printf '{"hooks":{}}\n' > "$hooks_file"

command -v jq >/dev/null || { echo "codex register-hooks: jq not installed" >&2; exit 1; }

# event|command|timeout
hooks=(
  'UserPromptSubmit|bash ~/.codex/hooks/q-quit.sh|5'
  'UserPromptSubmit|bash ~/.codex/hooks/d-detach.sh|5'
)

changed=0
for spec in "${hooks[@]}"; do
  IFS='|' read -r event cmd timeout <<<"$spec"
  if jq -e --arg ev "$event" --arg c "$cmd" \
       '.hooks[$ev][]?.hooks[]? | select(.command == $c)' "$hooks_file" >/dev/null; then
    continue
  fi
  tmp=$(mktemp "$hooks_file.XXXXXX")
  jq --arg ev "$event" --arg c "$cmd" --argjson t "$timeout" \
     '.hooks[$ev] = ((.hooks[$ev] // []) + [{hooks: [{type: "command", command: $c, timeout: $t}]}])' \
     "$hooks_file" > "$tmp"
  chmod --reference="$hooks_file" "$tmp"
  mv "$tmp" "$hooks_file"
  echo "codex register-hooks: added $event -> $cmd"
  changed=1
done
(( changed )) || echo "codex register-hooks: already registered"
