#!/usr/bin/env bash
# Antigravity CLI (agy) lifecycle hook (PreInvocation, PostToolUse):
# Powers /todo side pane, instant /todo <id> ticking, /todo off, and live list context sync.
# Always fails open with {} so agy is never blocked.
IFS= read -r -d '' input || true

# PostToolUse fast-path: skip anything that isn't editing ~/.cache/todo/
if [[ $input == *'"PostToolUse"'* ]]; then
  if [[ $input != *'.cache/todo/'* ]]; then
    printf '{}\n'
    exit 0
  fi
else
  # PreInvocation fast-path: skip follow-up model calls (invocationNum >= 1).
  if [[ $input =~ \"invocationNum\"[[:space:]]*:[[:space:]]*([1-9][0-9]*) ]]; then
    printf '{}\n'
    exit 0
  fi
  # Skip bare "q", "d", "detach" immediately so quit/detach don't wait on Python.
  if [[ $input =~ \"lastUserInput\"[[:space:]]*:[[:space:]]*\"[[:space:]]*(q|d|detach)[[:space:]]*\" ]]; then
    printf '{}\n'
    exit 0
  fi
  # Skip sessions with no todo file unless user typed /todo.
  if [[ ! ${input,,} == *'/todo'* ]]; then
    if [[ $input =~ \"conversationId\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]]; then
      conv_id=${BASH_REMATCH[1]}
      if [ ! -f "$HOME/.cache/todo/$conv_id.md" ]; then
        printf '{}\n'
        exit 0
      fi
    fi
  fi
fi

if [ -x "$HOME/.local/bin/agy-todo" ]; then
  exec "$HOME/.local/bin/agy-todo" hook <<<"$input"
fi
printf '{}\n'
