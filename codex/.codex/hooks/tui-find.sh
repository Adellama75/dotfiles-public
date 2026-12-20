#!/usr/bin/env bash
# Sourced by q-quit.sh and d-detach.sh: find the interactive Codex TUI a prompt was typed into.
#
#   codex_tui_find CWD   0: found, tui_pid and tui_mode (embedded|daemon) are set
#                        1: no TUI (headless run, desktop app, remote control, ...)
#                        2: several windows could be the one; refuse to guess
#   codex_tui_env        reload TMUX*, KITTY_*, SSH_* from the TUI's own environment
#
# Codex runs hooks in one of two places:
#
# - embedded (`--no-daemon`, `--dangerously-bypass-hook-trust`, or no daemon running): the hook is a
#   descendant of the TUI, so walking up /proc finds it.
# - shared daemon (`codex app-server ... --managed-daemon`, the default once it is running, also with
#   `--dangerously-bypass-approvals-and-sandbox`): the hook is a child of the daemon, which has no terminal
#   and whose environment is that of whichever shell first started it. Nothing in the hook payload names
#   the client, so the TUI is found in two steps:
#     1. `ss -xp`: the processes on the other end of the daemon's unix sockets are its clients. This drops
#        embedded TUIs and TUIs of another CODEX_HOME exactly.
#     2. the prompt was typed a moment ago, so the right TUI's pty was just read from. The kernel stamps
#        that on the pty's atime (what `w` shows as idle time), rounded to 8 s buckets, so "just now" means
#        the current bucket or the one before. One such client: that's it. Several (two windows used
#        within ~16 s): take the one whose cwd is the session's cwd, and if that doesn't settle it either,
#        return 2 rather than close the wrong window.
#   A prompt that came from somewhere else (phone, desktop app, `codex queue`) leaves no pty freshly read,
#   so nothing is closed.

# pid -> kind=tui | server | "" (anything else, including headless codex subcommands)
_codex_kind() {
  local p=$1 exe arg idx=0 sub=
  kind=
  exe=$(readlink "/proc/$p/exe" 2>/dev/null) || return 0
  exe=${exe% (deleted)}                 # codex updated itself while running
  [[ ${exe##*/} == codex ]] || return 0
  while IFS= read -r -d '' arg; do
    if (( idx > 0 )); then
      case $arg in
        --) break ;;
        app-server) sub=server; break ;;
        exec|e|review|mcp|plugin|queue|login|logout|cloud|debug|sandbox|doctor|update|features|completion|exec-server|remote-control|apply|a|archive|delete|unarchive|migrate-rollouts|migrate-nfs-db|help)
          sub=headless; break ;;
      esac
    fi
    (( ++idx ))
  done <"/proc/$p/cmdline" 2>/dev/null
  if [[ $sub == server ]]; then
    kind=server
  elif [[ -z $sub && $(readlink "/proc/$p/fd/0" 2>/dev/null) == /dev/pts/* ]]; then
    kind=tui
  fi
  return 0
}

codex_tui_find() {
  local cwd=${1:-} p=$$ st server= kind
  tui_pid= tui_mode=

  # embedded: the TUI is an ancestor. Stop at an app-server: past it there is only init.
  while (( p > 1 )); do
    _codex_kind "$p"
    if [[ $kind == tui ]]; then tui_pid=$p tui_mode=embedded; return 0; fi
    if [[ $kind == server ]]; then server=$p; break; fi
    st=$(cat "/proc/$p/stat" 2>/dev/null) || break
    st=${st##*) }
    read -r _ p _ <<<"$st"
  done
  [[ -n $server ]] || return 1
  command -v ss >/dev/null 2>&1 || return 1
  tui_mode=daemon

  # ss -xpH columns: netid state recv-q send-q local-addr local-inode peer-addr peer-inode users:(...)
  local clients c tty at now fresh=() match=()
  clients=$(ss -xpH 2>/dev/null | awk -v d="pid=$server," '
    { loc[NR] = $6; line[NR] = $0 }
    index($0, d) { peer[$8] = 1 }
    END {
      for (i = 1; i <= NR; i++) if (loc[i] in peer) {
        s = line[i]
        while (match(s, /pid=[0-9]+/)) { print substr(s, RSTART + 4, RLENGTH - 4); s = substr(s, RSTART + RLENGTH) }
      }
    }' | sort -u)
  printf -v now '%(%s)T' -1
  for c in $clients; do
    _codex_kind "$c"
    [[ $kind == tui ]] || continue
    tty=$(readlink "/proc/$c/fd/0" 2>/dev/null) || continue
    at=$(stat -c %X "$tty" 2>/dev/null) || continue
    (( at >= (now / 8 - 1) * 8 )) && fresh+=("$c")
  done

  case ${#fresh[@]} in
    0) return 1 ;;
    1) tui_pid=${fresh[0]}; return 0 ;;
  esac
  for c in "${fresh[@]}"; do
    [[ -n $cwd && $(readlink "/proc/$c/cwd" 2>/dev/null) == "$cwd" ]] && match+=("$c")
  done
  if (( ${#match[@]} == 1 )); then tui_pid=${match[0]}; return 0; fi
  return 2
}

# The hook's own environment is stripped (embedded) or the daemon's (stale: it belongs to whichever
# terminal started the daemon), so take the terminal variables from the TUI itself.
codex_tui_env() {
  local k v
  unset TMUX TMUX_PANE KITTY_WINDOW_ID KITTY_LISTEN_ON KITTY_PID SSH_CONNECTION SSH_CLIENT
  [[ -n ${tui_pid:-} && -r /proc/$tui_pid/environ ]] || return 0
  while IFS='=' read -r -d '' k v; do
    case $k in
      TMUX|TMUX_PANE|KITTY_WINDOW_ID|KITTY_LISTEN_ON|KITTY_PID|SSH_CONNECTION|SSH_CLIENT)
        [[ -n $v ]] && printf -v "$k" '%s' "$v" ;;
    esac
  done <"/proc/$tui_pid/environ"
  return 0
}
