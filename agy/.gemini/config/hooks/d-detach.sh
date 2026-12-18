#!/usr/bin/env bash
# PreInvocation hook: submitting a bare "d" or "detach" detaches the
# current session immediately without calling the model (matching q-quit.sh).
#
# Why a hook: agy 1.6+ claims `/detach` as a built-in TUI slash command for
# `agy server` ("Shared Server"), so the `detach` skill never sees `/detach`.
# Bare `d` and `detach` reach PreInvocation and detach in ~10-20ms with
# zero tokens while keeping agy alive and idle.
#
# Behaviour:
#   - Inside tmux (cumin): detaches every client from this session (`t` or
#     `cumin-reopen` brings it back; cumin-shell drops to a local lavender shell).
#   - Local bare kitty (lavender, outside tmux and not over SSH): aliases to
#     /background via `kitty-bg push` (moves the live kitty window into the
#     hidden background kitty OS window; `t` or `Alt-t` brings it back).
#   - Neither: reports that cleanly without calling the model.

IFS= read -r -d '' input || true

# Pure-bash fast-path: skip 99.9% of prompts without spawning jq.
re='"lastUserInput"[[:space:]]*:[[:space:]]*"([[:space:]]|\\[nrt])*(d|detach)([[:space:]]|\\[nrt])*"'
if [[ ! $input =~ $re ]]; then
  printf '{}\n'
  exit 0
fi

# Strictly validate via jq: first invocation of a turn, not a subagent, exact prompt.
parsed=$(jq -r '
  if ((.invocationNum // 0) != 0) then "skip"
  elif ((.rootConversationId // "") != "" and (.rootConversationId != (.conversationId // ""))) then "skip"
  else ((.lastUserInput // "") | gsub("^\\s+|\\s+$"; ""))
  end
' <<<"$input" 2>/dev/null) || { printf '{}\n'; exit 0; }

case "$parsed" in
  d|detach) ;;
  *) printf '{}\n'; exit 0 ;;
esac

# Walk up /proc to the nearest agy process. If agy self-updated mid-session,
# /proc/<pid>/exe may point to agy.<timestamp>.old or end in " (deleted)".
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
(( pid > 1 )) || { printf '{}\n'; exit 0; }   # not found (e.g. Antigravity IDE/App)

# Never hijack headless invocations (-p/--print/--prompt/acp).
idx=0
while IFS= read -r -d '' arg; do
  if (( idx > 0 )); then
    [[ $idx == 1 && $arg == acp ]] && { printf '{}\n'; exit 0; }
    case "$arg" in
      --) break ;;
      -p|--print|--prompt|-p=*|--print=*|--prompt=*) printf '{}\n'; exit 0 ;;
    esac
  fi
  (( ++idx ))
done <"/proc/$pid/cmdline" 2>/dev/null

# Recover terminal env vars from the agy process if stripped in the hook env.
if [ -r "/proc/$pid/environ" ]; then
  while IFS='=' read -r -d '' k v; do
    case "$k" in
      TMUX|TMUX_PANE|KITTY_WINDOW_ID|KITTY_LISTEN_ON|KITTY_PID|SSH_CONNECTION|SSH_CLIENT)
        [ -z "${!k:-}" ] && [ -n "$v" ] && printf -v "$k" '%s' "$v"
        ;;
    esac
  done <"/proc/$pid/environ"
fi

quiet_terminate() {
  jq -nc --arg msg "$1" \
    '{injectSteps:[{systemMessage:{systemMessage:"",metadata:{user_markdown:$msg}}}],terminationBehavior:"terminate"}'
  exit 0
}

if [ -n "${TMUX_PANE:-}" ] && command -v tmux >/dev/null 2>&1; then
  tmux_args=()
  if [ -n "${TMUX:-}" ]; then
    sock=${TMUX%%,*}
    [ -n "$sock" ] && tmux_args=(-S "$sock")
  fi
  sid=$(tmux "${tmux_args[@]}" display-message -p -t "$TMUX_PANE" '#{session_id}' 2>/dev/null) || sid=
  sess=$(tmux "${tmux_args[@]}" display-message -p -t "$TMUX_PANE" '#S' 2>/dev/null) || sess=
  if [ -n "$sid" ]; then
    tmux "${tmux_args[@]}" detach-client -s "$sid" >/dev/null 2>&1 || true
    quiet_terminate "detached ${sess:-$sid}"
  fi
  quiet_terminate "not inside an active tmux session — nothing to detach"
fi

if [ -n "${KITTY_WINDOW_ID:-}" ] && [ -z "${SSH_CONNECTION:-}${SSH_CLIENT:-}" ]; then
  kbg=$(command -v kitty-bg 2>/dev/null || echo "$HOME/.local/bin/kitty-bg")
  if [ -x "$kbg" ]; then
    kargs=()
    [ -n "${KITTY_LISTEN_ON:-}" ] && kargs+=(--to "$KITTY_LISTEN_ON")
    kargs+=(push "$KITTY_WINDOW_ID")
    if out=$("$kbg" "${kargs[@]}" 2>&1); then
      quiet_terminate "${out%%$'\n'*}"
    else
      quiet_terminate "detach failed: ${out%%$'\n'*}"
    fi
  fi
  quiet_terminate "kitty-bg not found at $kbg"
fi

quiet_terminate "not inside tmux or local kitty — nothing to detach"
