# --- truecolor inside tmux ---
# Claude Code <= 2.1.326 clamped to 256 colours inside tmux unless this flag was set. Since ~2.1.339 the
# flag does nothing and COLORTERM=truecolor (05-colorterm.zsh, and tmux's global env) is what counts
# (tested 2.1.354, 21 Dec 2026). Kept in case an older build runs.
export CLAUDE_CODE_TMUX_TRUECOLOR=1
# Keep Claude Code's native terminal cursor visible so ssh typeahead can predict keystrokes.
export CLAUDE_CODE_NATIVE_CURSOR=1

# --- AI CLIs ---
# cc = claude. Only shadows the C compiler at the interactive prompt: aliases
# never reach make, scripts or `sh -c`, which find /usr/bin/cc via PATH.
# Must be defined BEFORE command_not_found_handler below: zsh expands aliases
# when a function is defined, so a later alias would leave `cc` meaning the compiler.
#
# cc is a function so it can boost startup on power-saver: Claude Code's startup is a
# ~1 s CPU burst, and power-saver (amd-pstate EPP "power") runs it at half speed
# (lavender 26 Nov 2026: 1.1 s to the prompt vs 0.5 s balanced; with this boost 0.66 s).
# The performance hold lasts as long as `sleep 3`, then power-saver comes back by itself.
# Only fires when EPP is "power", so cumin (always performance) never pays for it.
# `function cc` + unalias: the name must not alias-expand when this file is re-sourced.
unalias cc 2>/dev/null
function cc {
  local epp=/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference
  if [[ -r $epp && "$(<$epp)" == power ]] && (( $+commands[powerprofilesctl] )); then
    powerprofilesctl launch -p performance -r "claude startup" sleep 3 &>/dev/null &!
  fi
  claude --dangerously-skip-permissions "$@"   # bare `q` quits via ~/.claude/hooks/q-quit.sh
}
alias cx='codex --dangerously-bypass-approvals-and-sandbox'   # `codex` is the function below: cx -c, cx -r work

# agy rejects bare positional prompts (reserving positionals for subcommands),
# so wrap it to default non-subcommand positional args to -i (interactive mode).
# Aliases expanding to `agy ...` inherit this automatically.
unalias agy 2>/dev/null
function agy {
  emulate -L zsh
  local -a flags=()
  local arg flag has_prompt=0 end_flags=0 i=1
  while (( i <= $# )); do
    arg="${argv[$i]}"
    if [[ "$arg" == "--" ]]; then
      end_flags=1
      (( i++ ))
      break
    fi
    [[ "$arg" != -* || "$arg" == "-" ]] && break

    # Go's flag package treats -foo and --foo identically; strip 1-2 leading dashes.
    flag="${arg#-}"
    flag="${flag#-}"

    case "$flag" in
      p=*|print=*|prompt=*|i=*|prompt-interactive=*)
        has_prompt=1
        flags+=("$arg")
        (( i++ ))
        ;;
      p|print|prompt|i|prompt-interactive)
        has_prompt=1
        flags+=("$arg")
        (( i++ ))
        (( i <= $# )) && { flags+=("${argv[$i]}"); (( i++ )); }
        ;;
      add-dir|agent|conversation|r|resume|effort|input-format|json-schema|\
      log-file|mode|model|output-format|print-timeout|project|settings|v)
        flags+=("$arg")
        (( i++ ))
        (( i <= $# )) && { flags+=("${argv[$i]}"); (( i++ )); }
        ;;
      *)
        flags+=("$arg")
        (( i++ ))
        ;;
    esac
  done

  if (( has_prompt || i > $# )); then
    command agy "$@"
    return $?
  fi

  if (( ! end_flags )); then
    case "${argv[$i]}" in
      acp|agent|agents|changelog|conversations|help|install|mcp|\
      mic-serve|models|plugin|plugins|remote-control|update)
        command agy "$@"
        return $?
        ;;
    esac
  fi

  local prompt="${(j: :)argv[$i,-1]}"
  command agy "${flags[@]}" -i "$prompt"
}

# codex speaks its own dialect: continuing is a subcommand (`codex resume --last`), -c means --config
# and -p means --profile. This wrapper takes the flags cc and agy take, so one set of reflexes works in
# all three (and in aliases that expand to `codex ...`, like cx):
#
#   -c, --continue                      -> codex resume --last
#   -r, --resume, --conversation [id]   -> codex resume [id]        (no id: the picker)
#   --fork-session, with -c or -r       -> codex fork ...           (a copy, the original stays as it was)
#   -p, --print, --prompt "text"        -> codex exec "text"        (answer and exit)
#   -i, --prompt-interactive "text"     -> codex "text"
#   --dangerously-skip-permissions      -> --dangerously-bypass-approvals-and-sandbox
#   --effort <level>                    -> -c model_reasoning_effort="<level>"   (max -> xhigh)
#   -v                                  -> --version
#
# Codex's own meaning wins where the next word settles it: `-c key=value` is still a config override,
# `-p name` a profile if ~/.codex/name.config.toml exists, `-i file` an image if the file exists.
# Translation stops at the first word that isn't a flag, so real subcommands (`codex exec -c ...`,
# `codex mcp ...`) and everything after a prompt pass through untouched.
unalias codex 2>/dev/null
function codex {
  emulate -L zsh
  local -a out=() rest=()
  local mode= sub=resume id= arg next i=1 n=$#
  while (( i <= n )); do
    arg=$argv[i]
    next=${argv[i+1]-}
    case $arg in
      --) break ;;
      -c)
        # a config override starts with a dotted key: model="o3", tui.x=1, projects."/a b".trust_level=...
        if (( i < n )) && [[ $next =~ '^[[:alnum:]_-]+(\.[[:alnum:]_-]+)*(=|\.")' ]]; then
          out+=(-c "$next"); (( i += 2 )); continue
        fi
        mode=continue ;;
      --continue) mode=continue ;;
      -r|--resume|--conversation)
        mode=resume
        if (( i < n )) && [[ $next != -* ]]; then id=$next; (( i++ )); fi ;;
      --resume=*|--conversation=*) mode=resume; id=${arg#*=} ;;
      --fork-session) sub=fork ;;
      -p)
        if (( i < n )) && [[ -f ${CODEX_HOME:-$HOME/.codex}/$next.config.toml ]]; then
          out+=(-p "$next"); (( i += 2 )); continue
        fi
        mode=print ;;
      --print|--prompt) mode=print ;;
      -i)
        if (( i < n )) && [[ -e ${next%%,*} ]]; then
          out+=(-i "$next"); (( i += 2 )); continue
        fi ;;                              # agy's -i: the prompt is the next word, nothing to add
      --prompt-interactive) ;;
      --dangerously-skip-permissions) out+=(--dangerously-bypass-approvals-and-sandbox) ;;
      --effort)
        if (( i < n )); then out+=(-c "model_reasoning_effort=\"${next/#%max/xhigh}\""); (( i++ )); fi ;;
      --effort=*) next=${arg#*=}; out+=(-c "model_reasoning_effort=\"${next/#%max/xhigh}\"") ;;
      -v) out+=(--version) ;;
      # codex flags that take a value: keep the pair together so the value isn't read as the prompt
      --config|--enable|--disable|--remote|--remote-auth-token-env|--image|-m|--model|--local-provider|\
      --profile|-s|--sandbox|-C|--cd|--add-dir|-a|--ask-for-approval)
        out+=("$arg")
        if (( i < n )); then out+=("$next"); (( i++ )); fi ;;
      -*) out+=("$arg") ;;
      *) break ;;
    esac
    (( i++ ))
  done
  rest=("${(@)argv[i,-1]}")

  # Fast-path proxy for instant `q` quit and `d` detach under the shared daemon:
  # intercepts bare q/d at the daemon unix socket (~2 ms after Enter, skipping Codex's
  # 0.4-1.5 s step_preparation before UserPromptSubmit). Falls back silently to direct
  # codex + hooks if unavailable.
  local -a remote=()
  if [[ ${CODEX_FAST_PROXY:-1} != 0 && -t 0 && -t 1 && $mode != print ]]; then
    local want_proxy=1 f
    for f in "${out[@]}"; do
      case $f in
        --no-daemon|--remote|--remote=*|--dangerously-bypass-hook-trust|-h|--help|-V|--version)
          want_proxy=0; break ;;
      esac
    done
    if (( want_proxy )) && [[ -z $mode ]] && (( ${#rest} )); then
      case ${rest[1]} in
        exec|e|review|mcp|plugin|queue|login|logout|cloud|debug|sandbox|doctor|update|features|\
        completion|app-server|exec-server|remote-control|apply|a|archive|delete|unarchive|\
        migrate-rollouts|migrate-nfs-db|help)
          want_proxy=0 ;;
      esac
    fi
    if (( want_proxy )); then
      for f in "${rest[@]}"; do
        [[ $f == -- ]] && break
        case $f in
          --no-daemon|--remote|--remote=*|--dangerously-bypass-hook-trust|-h|--help|-V|--version)
            want_proxy=0; break ;;
        esac
      done
    fi
    if (( want_proxy )); then
      local ch=${CODEX_HOME:-$HOME/.codex}
      local pscript=$HOME/.codex/hooks/codex-fast-proxy.py
      local pstate=$ch/app-server-control/fast-proxy.state
      local ppid= psock= k v
      if [[ -r $pstate && -r $pscript && ! $pscript -nt $pstate ]]; then
        while IFS='=' read -r k v; do
          case $k in pid) ppid=$v ;; sock) psock=$v ;; esac
        done < "$pstate"
        if [[ -n $ppid && -S $psock ]] && kill -0 "$ppid" 2>/dev/null; then
          remote=("--remote=unix://$psock")
        fi
      fi
      if (( ! ${#remote} )) && [[ -r $pscript ]]; then
        psock=$(python3 "$pscript" --ensure 2>/dev/null)
        [[ -n $psock && -S $psock ]] && remote=("--remote=unix://$psock")
      fi
    fi
  fi

  case $mode in
    continue) command codex "${remote[@]}" $sub --last "${out[@]}" "${rest[@]}" ;;
    resume)   command codex "${remote[@]}" $sub ${id:+"$id"} "${out[@]}" "${rest[@]}" ;;
    print)    command codex exec "${out[@]}" "${rest[@]}" ;;
    *)        command codex "${remote[@]}" "${out[@]}" "${rest[@]}" ;;
  esac
}

alias gc='agy --dangerously-skip-permissions'
alias neon='agy --dangerously-skip-permissions --model gemini-4-neon --effort xhigh'
alias fh='freehand'

# --- let unmatched globs (e.g. "file?") pass through literally instead of erroring,
#     so command_not_found_handler can route them to claude ---
setopt no_nomatch

# --- route natural-language input to claude when it isn't a real command ---
command_not_found_handler() {
  local input="$*"
  local words=$#
  # never route to claude from inside a Claude Code shell (CLAUDECODE=1) --
  # a scripted unknown command would spawn claude, which reruns it, recursively
  if [[ -n "$CLAUDECODE" ]]; then
    print -u2 "zsh: command not found: $1"
    return 127
  fi
  if (( words >= 3 )) || [[ "$input" == *"?"* || "$input" == *. || "$input" == *! ]]; then
    cc "$input"
    return $?
  fi
  print -u2 "zsh: command not found: $1"
  return 127
}

# --- ZLE widget: catch natural language BEFORE zsh parses the first word,
#     so prompts starting with real commands (make/test/find/time/...) still route ---
_claude_maybe_route() {
  emulate -L zsh

  # only at the start of a fresh command (skip heredocs, continuations, vared)
  if [[ "$CONTEXT" != start ]]; then
    zle .accept-line
    return
  fi

  local buf="$BUFFER"

  # skip empty / whitespace-only / already-claude invocations
  if [[ -z "${buf// }" || "$buf" == (cc|claude)(|[[:space:]]*) ]]; then
    zle .accept-line
    return
  fi

  local route=0

  # ending punctuation reads as prose
  # trailing '.' only counts when preceded by a letter AND the buffer has a
  # space — otherwise it eats paths like `cd ..`, `git add .`, `ls .`
  case "$buf" in
    *\?|*\!) route=1 ;;
    *[[:space:]]*[[:alpha:]].) route=1 ;;
  esac

  # tokenize by stripping non-alphanumerics to spaces — robust to apostrophes
  # ("wasn't"), commas, quotes, etc. that would confuse shell tokenization.
  # Skip option flags (-i, --foo) first, otherwise `sudo -i`, `ls -h`, etc.
  # become the bare token "i"/"h" and get mistaken for prose ("i", pronoun).
  if (( ! route )); then
    local w t first=1
    for w in ${(z)buf}; do
      # the first word gets a pass if it's a real command/builtin/alias --
      # otherwise `which codex`, `time make` etc. read as prose. Later
      # prose words ("which is faster?") still route.
      if (( first )); then
        first=0
        whence -w -- "$w" &>/dev/null && continue
      fi
      [[ "$w" == -* ]] && continue
      # skip quoted args ("the corrected message", 'it works') -- quoted
      # text after a real command is data, not a prompt
      [[ "$w" == [\"\']* ]] && continue
      # skip real paths — splitting them on punctuation turns filenames into
      # prose ("thrift-list-us-2026.md" -> ... "us" ...)
      [[ "$w" == */* || -e "${~${(Q)w}}" ]] && continue
      # skip emails and hostnames (user@host, foo.bar.tld) -- cleaning them
      # splits ".me"/".it"/".us" TLDs into pronouns and misroutes real commands
      [[ "${(Q)w}" == *@* || "${(Q)w}" == *.[[:alpha:]]* ]] && continue
      local cleaned="${${(L)w}//[^[:alnum:][:space:]]/ }"
      for t in ${=cleaned}; do
        case "$t" in
          the|is|are|was|were|what|why|how|when|where|who|which|whose|\
          can|could|should|would|will|shall|please|\
          i|me|my|we|us|our|you|your|he|him|his|she|her|it|its|they|them|their|\
          this|that|these|those|there|about)
            route=1
            break 2
            ;;
        esac
      done
    done
  fi

  if (( route )); then
    BUFFER="cc ${(q)buf}"
  fi
  zle .accept-line
}
# widget disabled 2026-10-19: it hijacked real commands (git commit -m "the fix",
# user.email foo@bar.me). command_not_found_handler above is the only router now.
# re-enable with:  zle -N accept-line _claude_maybe_route
