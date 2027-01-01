#!/usr/bin/env bash
# Antigravity CLI (agy) lifecycle hook (PreInvocation, PostToolUse):
# Powers /todo side pane, instant /todo <id> ticking, persistent pinned lists
# (/todo daily, /todo @path), /todo off, and live list context sync.
# Always fails open with {} so agy is never blocked.
IFS= read -r -d '' input || true

conv_id=""
if [[ $input =~ \"conversationId\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]]; then
  conv_id=${BASH_REMATCH[1]}
fi

# PostToolUse fast-path: skip anything that isn't editing ~/.cache/todo/ or this session's linked file.
if [[ $input == *'"PostToolUse"'* ]]; then
  match=0
  if [[ $input == *'.cache/todo/'* ]]; then
    match=1
  elif [ -n "$conv_id" ] && [ -s "$HOME/.cache/todo/.links/$conv_id" ]; then
    linked=$(head -n 1 "$HOME/.cache/todo/.links/$conv_id" | tr -d '\r')
    if [ -n "$linked" ]; then
      base=$(basename "$linked")
      if [[ $input == *"$linked"* ]] || [[ $input == *"$base"* ]]; then
        match=1
      fi
    fi
  fi
  if [ "$match" -eq 0 ]; then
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
  # Skip sessions with no todo file, link, env handoff, or active pane unless user typed /todo.
  if [[ ! ${input,,} == *'/todo'* ]] && [ -z "${TODO_FILE:-}" ]; then
    has_pane=0
    shopt -s nullglob
    panes=("$HOME/.cache/todo/.panes"/*.json)
    (( ${#panes[@]} > 0 )) && has_pane=1
    if [ "$has_pane" -eq 0 ] && [ -n "$conv_id" ]; then
      if [ ! -f "$HOME/.cache/todo/$conv_id.md" ] && [ ! -s "$HOME/.cache/todo/.links/$conv_id" ]; then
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
