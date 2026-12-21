# codex stow package: Codex CLI hooks

Stows global hook scripts into `~/.codex/hooks/` (`q-quit.sh`, `d-detach.sh`, and `register-hooks.sh`).
`hooks.json` itself is merged in idempotently by `register-hooks.sh` so existing
machine-specific hooks (such as `PreToolUse` `install-guard.sh`) are preserved:

```sh
cd ~/dotfiles-public && stow --no-folding -t ~ codex
bash ~/.codex/hooks/register-hooks.sh
```

Note: on first run after adding a new hook to `~/.codex/hooks.json`, Codex will ask
once to trust the new hook.

## Files

- `.codex/hooks/q-quit.sh`: `UserPromptSubmit` hook. A bare `q` prompt quits an
  interactive Codex TUI **and closes the terminal behind it** (matching
  `~/.claude/hooks/q-quit.sh` and `~/.gemini/config/hooks/q-quit.sh`). Guards
  against ever killing the shared `codex app-server` daemon or headless invocations.
  Under the daemon only the TUI client is closed; the session stays in the daemon and
  `codex resume` (`cx -c`) brings it back.
- `.codex/hooks/d-detach.sh`: `UserPromptSubmit` hook. A bare `d`, `detach`,
  or `/detach` detaches an interactive Codex TUI immediately without calling the
  model (tmux `detach-client` on cumin; `kitty-bg push` in local bare kitty on
  lavender).
- `.codex/hooks/codex-fast-proxy.py`: local Unix-socket WebSocket proxy between interactive
  Codex TUIs (`codex --remote=unix://...`) and the managed daemon. Intercepts bare `q` and
  `d`/`detach`/`/detach` ~2 ms after Enter — before Codex's 0.4–1.5 s `step_preparation` and
  before `UserPromptSubmit` hooks — and identifies the exact TUI via `SO_PEERCRED` (no
  two-window ambiguity). Auto-started on demand by `function codex` (`zsh/.config/zsh/60-claude.zsh`)
  and `codex-resurrect` (`tmux/.local/bin/agent-resurrect`), with zero-downtime `SIGUSR1` handoff
  on updates. Set `CODEX_FAST_PROXY=0` to disable.
- `.codex/hooks/tui-find.sh`: sourced by both hooks; finds the TUI a prompt was typed into (next section).
- `.codex/hooks/register-hooks.sh`: merges `q-quit.sh` and `d-detach.sh` into
  `~/.codex/hooks.json` idempotently with `jq`.
- `test/q-quit-test.sh`: end-to-end tests of both hooks (not stowed; see `.stow-local-ignore`).
- `test/codex-flags-test.zsh`: tests the `codex` wrapper function (last section).

## Where hooks run, and how the hooks find your window

Codex runs a hook in one of two places, and the hooks have to cope with both:

- **Embedded**: with `--no-daemon`, with `--dangerously-bypass-hook-trust`, or when no daemon is running,
  the TUI runs the hook itself. The hook is a descendant of the TUI, so walking up `/proc` finds it.
- **Shared daemon**: once `codex app-server ... --managed-daemon` is running (always on cumin), a plain
  `codex`, and `cx` too, is only a client of it, and the *daemon* runs the hook. The hook is then a child of
  a process with no terminal, its `TMUX`/`KITTY_*` variables are those of whichever shell first started the
  daemon, and nothing in the hook's input says which client sent the prompt. Until 20 Dec 2026 the hooks
  only walked up `/proc`, found no TUI, and let `q` through to the model.

Under the daemon `tui-find.sh` works it out in two steps (used when `codex` connects directly to the
daemon without `codex-fast-proxy.py`, e.g. `command codex` or `CODEX_FAST_PROXY=0`):

1. `ss -xH` (without `-p`, ~4 ms) paired with `/proc/<server>/fd` and only `codex` processes' `/proc/<pid>/fd`
   finds the daemon's clients. That excludes embedded TUIs and those of another `CODEX_HOME` exactly.
2. The prompt was typed a moment ago, so the right TUI has just read from its pty, and the kernel records
   that as the pty's access time (the number `w` shows as idle time), in 8 s steps. A client whose pty was
   read in the current or previous step is "fresh". One fresh client: that is the window. Several (you used
   two Codex windows within ~16 s): the one whose working directory is the session's. Still a tie: the hook
   blocks the prompt with "unclear which one" and closes nothing. Trying again a few seconds later works.

A `q` sent from somewhere that isn't a terminal (phone, desktop app, `codex queue`) leaves no pty fresh, so
nothing is closed. Both hooks then take `TMUX`, `TMUX_PANE`, `KITTY_*` and `SSH_*` from the TUI's own
`/proc/<pid>/environ`, never from the hook's environment.

## Testing

**Never pipe `{"prompt":"q"}` into `q-quit.sh` from inside a Codex session**: it closes that session.

```sh
bash ~/dotfiles-public/codex/test/q-quit-test.sh                      # the stowed hooks, ~2 min
CODEX_HOOKS_DIR=/some/copy/.codex/hooks bash .../q-quit-test.sh       # a copy that isn't stowed yet
zsh ~/dotfiles-public/codex/test/codex-flags-test.zsh                 # the wrapper, instant
```

`q-quit-test.sh` starts throwaway codex TUIs in a private tmux server and in a bare pty: embedded ones in an
isolated `CODEX_HOME`, and daemon clients under a fake `HOME` with a daemon of their own, so your sessions
and your daemon are never involved. Things it has to get right, each learnt by breaking something:

- `check_for_update_on_startup = false` in the throwaway config. Otherwise the second launch shows "Update
  available", the test's Enter picks "Update now", and the test then kills `npm` halfway through replacing
  codex (20 Dec 2026 on lavender; fixed by moving npm's `.codex-*` leftovers in `~/.npm-global` back).
- Keys are typed only when the composer is on screen.
- Under the daemon there is no per-run trust bypass (that flag forces embedded mode), so the fake HOME's
  `config.toml` carries `trusted_hash` values copied from the real one. The hash covers the hook definition
  (command and timeout), not the script or the machine. If Codex changes how it hashes, the daemon cases
  fail with "Hooks need review" on screen: copy the new hashes from `~/.codex/config.toml`.
- The attached tmux client's stdin must stay open: `script` types ctrl-D at EOF, and a daemon client
  disconnects on one ctrl-D.
- A session name must not be a prefix of another (`tmux -t` matches prefixes).

## The `codex` wrapper (cc/agy flags)

`zsh/.config/zsh/60-claude.zsh` defines a `codex` function for interactive shells so the flags `cc` and
`agy` take also work here, including through `cx`:

| typed | runs |
| --- | --- |
| `cx -c`, `--continue` | `codex resume --last` (most recent session in this directory) |
| `cx -r`, `--resume`, `--conversation` | `codex resume` (the picker) |
| `cx -r <id or name>` | `codex resume <id or name>` |
| `--fork-session` with `-c` or `-r` | `codex fork ...` (continue in a copy) |
| `cx -p "text"`, `--print`, `--prompt` | `codex exec "text"` (answer and exit) |
| `cx -i "text"`, `--prompt-interactive` | `codex "text"` |
| `--dangerously-skip-permissions` | `--dangerously-bypass-approvals-and-sandbox` |
| `--effort high` | `-c model_reasoning_effort="high"` (`max` becomes `xhigh`) |
| `-v` | `--version` |

Codex's own meaning of a flag wins when the next word settles it: `-c model="o3"` is still a config
override, `-p work` a profile if `~/.codex/work.config.toml` exists, `-i shot.png` an image if the file
exists. Translation stops at the first word that isn't a flag, so `codex exec -c ...`, `codex mcp ...` and
anything after a prompt are passed through as typed. Scripts and other programs call the real binary and
never see the function.
