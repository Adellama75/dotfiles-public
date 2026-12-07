# `c` opens a fresh tmux session on cumin (and `c <cmd>` runs a one-off command
# on cumin, like `cumin <cmd>`).
#
# - On cumin itself, outside tmux (e.g. plain `ssh cumin`):
#     creates a fresh numbered tmux session (1, 2, ...) and attaches.
#     Inside tmux on cumin, `c` is left unset (already in a cumin tmux shell).
# - On Termux (galangal):
#     `c` and bare `cumin` both open a fresh cumin tmux session via cumin-tmux
#     (reconnects on drops, `t` works inside). `cumin <cmd>` / `c <cmd>` stay
#     one-off ssh commands.
# - On a local lavender shell (not inside ssh, ~/dev/kitty-session/bin/cumin-shell
#   present):
#     bare `c` execs cumin-shell (pairs with cumin-shell dropping you back here
#     when you leave cumin). `c <cmd>` forwards to `cumin "$@"`.
# - Anywhere else that knows `cumin` (moose-wsl, or inside ssh on another host):
#     bare `c` opens a fresh cumin tmux session via cumin-tmux (if available) or
#     directly over `ssh -t cumin`; `c <cmd>` forwards to `cumin "$@"`.

unalias c 2>/dev/null
unset -f c 2>/dev/null

if [[ ${${HOST%%.*}:l} == cumin ]]; then
  if [[ -z ${TMUX:-} ]] && (( $+commands[tmux] )); then
    function c {
      local d=${PWD:-$HOME/dev}
      [[ -d $d ]] || d=$HOME/dev
      local sid n=1
      until sid=$(tmux new-session -d -s "$n" -P -F '#{session_id}' -c "$d" 2>/dev/null); do
        if (( ++n > 999 )); then
          sid=$(tmux new-session -d -P -F '#{session_id}' -c "$d") || return
          break
        fi
      done
      if [[ -n ${SSH_CONNECTION:-} ]]; then
        exec tmux attach-session -t "$sid"
      else
        tmux attach-session -t "$sid"
      fi
    }
  fi
elif [[ -n ${TERMUX_VERSION:-} ]]; then
  if [[ -z ${SSH_CONNECTION:-} ]]; then
    unalias cumin 2>/dev/null
    function cumin {
      if (( $# )); then
        if [[ -t 0 && -t 1 ]]; then command ssh -t cumin "$@"; else command ssh cumin "$@"; fi
      else
        cumin-tmux
      fi
    }
  fi
  function c {
    if (( $# )); then
      if [[ -t 0 && -t 1 ]]; then command ssh -t cumin "$@"; else command ssh cumin "$@"; fi
    else
      cumin-tmux
    fi
  }
elif [[ -z ${SSH_CONNECTION:-} && -x ~/dev/kitty-session/bin/cumin-shell ]]; then
  function c {
    if (( $# )); then
      cumin "$@"
    else
      exec ~/dev/kitty-session/bin/cumin-shell
    fi
  }
elif (( ${SSH_HOSTS[(Ie)cumin]:-0} )); then
  function c {
    if (( $# )); then
      cumin "$@"
    elif (( $+commands[cumin-tmux] )); then
      CUMIN_CLIENT_PREFIX="tmux-${${HOST%%.*}:l}" cumin-tmux
    elif [[ -x ~/dotfiles-public/tmux/.local/bin/cumin-tmux ]]; then
      CUMIN_CLIENT_PREFIX="tmux-${${HOST%%.*}:l}" ~/dotfiles-public/tmux/.local/bin/cumin-tmux
    else
      command ssh -t cumin 'n=1; until sid=$(tmux new-session -d -s "$n" -P -F "#{session_id}" -c "$HOME/dev" 2>/dev/null); do n=$((n + 1)); [ "$n" -gt 999 ] && { sid=$(tmux new-session -d -P -F "#{session_id}" -c "$HOME/dev"); break; }; done; exec tmux attach-session -t "$sid"'
    fi
  }
fi
