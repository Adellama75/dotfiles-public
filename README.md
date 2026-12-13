# dotfiles-public

The shareable half of my dotfiles (kitty, tmux, bat, mpv, X11, bash/zsh startup, npm,
a `claude` package (Claude Code hooks: bare `q` quits, see `claude/.claude/hooks/`),
an `agy` package (Antigravity CLI hooks: bare `q` quits and `agent-inbox` DM registration/mailbox, see `agy/.gemini/config/`),
a `codex` package (Codex CLI hooks: bare `q` quits, see `codex/.codex/hooks/`),
a `termux` package (Catppuccin Mocha palette for the Termux app, matching the kitty theme),
and a `bin` package of small scripts: `clp` copies files/stdin to the clipboard (xclip, or OSC 52 over ssh with no display),
`sshpaste` pastes a clipboard image into a Claude Code prompt running over ssh+tmux,
`airdrop` sends/receives files with Apple devices via OWL + OpenDrop,
`sioyek-copy-on-select` mirrors sioyek's mouse selection into the clipboard so ctrl+v works; needs python3-xlib, xinput, xclip).
`claude-transcript` shows a running Claude Code session's conversation (your messages and its replies, no tool output) in less.
`agy-transcript` is an interactive browser-style search over a running `agy` conversation (your messages and replies only, no tool output/thinking; live yellow/orange highlights, Enter / shift+Enter / Up / Down, Esc or ctrl+f to close), wired to `ctrl+f` in kitty `agy` windows via `agy-find` (overlay locally, tmux popup via `prefix F` on cumin).
`clamshell` (`cs`) toggles Lavender's "Stay Awake" inhibitor (`nosleep.service`, synced with the GNOME Quick Settings toggle; forwards from cumin over ssh).
`kvm-type` sends text and USB HID key chords (ctrl, shift, alt/opt, cmd/meta, function keys, arrows; `us`/`uk`/`uk-mac` layouts) to a JetKVM over SSH (`/dev/hidg0`).
`fix-icon` fixes missing/generic GNOME dock icons for open X11 windows by matching processes back to their `.desktop` entry (patching `StartupWMClass=`) or generating one from `_NET_WM_ICON` (`--list`, `--pick`, `--pin`, `--trust-desktop`).
`claude-mods/` is not a stow package: it holds Claude Code mods (`find`, `past-verbs`, `todo`), added once with `claude plugin marketplace add ~/dotfiles-public/claude-mods` and `claude plugin install <name>@ada-mods`.
`todo` (Claude Code mod `todo@ada-mods` and Antigravity CLI `agy-todo` + `/todo` skill/hook) keeps each session's steps in `~/.cache/todo/<session-id>.md` and displays them in a live 46-column side pane (native pane in Claude Code; tmux split or kitty split in `agy`), with auto-folding of finished steps, `/todo 3` ticking, and `/todo off` to close.
`find` is ctrl+f in a kitty Claude window: matches highlighted in place, Enter / shift+Enter to step, Esc or Tab to close (needs python3). Over ssh/tmux it is a bar above the prompt; for a claude running straight in a kitty window the prompt box itself is the find bar and Up / Down step too, which needs `"alt+j": "app:diffFileListDown"` and `"alt+k": "app:diffFileListUp"` under `Global` in `~/.claude/keybindings.json`.
`hyfetch` is the fetch config (lesbian flag, vertical); the binary comes from `packages/apt.txt`, or `pip install hyfetch` on Termux.
Personal config lives in a separate private repo.

Each top-level directory is a [GNU Stow](https://www.gnu.org/software/stow/) package that mirrors `~`:

```sh
git clone https://github.com/Adellama75/dotfiles-public ~/dotfiles-public
cd ~/dotfiles-public && stow --no-folding -t ~ tmux bat   # pick the packages you want
```

## claude

Stows `~/.claude/hooks/*` only; `~/.claude/settings.json` is per-machine (Claude Code
rewrites it) so it is not tracked. After stowing, register the hooks once:

```sh
stow --no-folding -t ~ claude && bash ~/.claude/hooks/register-hooks.sh
```

`register-hooks.sh` is idempotent, so a dotfiles auto-pull job can call it every run.
