# agy stow package: Antigravity CLI hooks

Stows global hooks into `~/.gemini/config/` (`hooks.json`, `hooks/q-quit.sh`, `hooks/d-detach.sh`, `hooks/agent-inbox.sh`, `hooks/agy-todo.sh`).
Unlike Claude Code, `agy` keeps hooks in a dedicated `hooks.json` separate from
`~/.gemini/antigravity-cli/settings.json`, so no registration script is needed:

```sh
cd ~/dotfiles-public && stow --no-folding -t ~ agy
```

## Files

- `.gemini/config/hooks.json`: registers `q-quit` (`PreInvocation`), `d-detach` (`PreInvocation`), `agent-inbox` (`PreInvocation`, `Stop`), and `agy-todo` (`PreInvocation`, `PostToolUse`).
- `.gemini/config/hooks/q-quit.sh`: `PreInvocation` hook. A bare `q` prompt quits
  `agy` **and closes the terminal behind it** (matching `~/.claude/hooks/q-quit.sh`).
- `.gemini/config/hooks/d-detach.sh`: `PreInvocation` hook. A bare `d` or `detach`
  detaches immediately without calling the model (tmux `detach-client` on cumin;
  `kitty-bg push` in local bare kitty on lavender). Needed because `agy` 1.6+
  intercepts `/detach` as a built-in TUI slash command for `agy server`.
- `.gemini/config/hooks/agent-inbox.sh`: registers interactive `agy` sessions (`pid`, `conversationId`, `cwd`) for zero-keystroke DMs (`~/dev/ai-tooling`) and drains any queued mailbox DMs on `PreInvocation`/`Stop`.
- `.gemini/config/hooks/agy-todo.sh` + `.gemini/config/skills/todo/SKILL.md`: `/todo` side pane for `agy` (matching the Claude Code `todo` mod). Uses `~/.local/bin/agy-todo` to open a 46-column live side pane beside `agy` (tmux split or local kitty split), tick steps immediately with `/todo 3`, close with `/todo off`, and keep `agy` synced with `~/.cache/todo/<conversationId>.md`.
- `test/q-quit-test.sh`, `test/d-detach-test.sh`, & `test/agy-todo-test.py`: end-to-end tests (not stowed; see `.stow-local-ignore`).

## How q-quit works

1. Read `lastUserInput` from stdin JSON; anything other than a bare `q` → print
   `{}` and exit 0.
2. Walk up `/proc` to the nearest `agy` process (matching `agy`, `agy.<ts>.old`,
   or ` (deleted)` suffixes in case `agy` self-updated mid-session). If none is
   found (e.g. Antigravity IDE/App), print `{}` and exit 0.
3. For interactive sessions (not `-p`/`--print`/`--prompt`/`acp`), start a
   double-forked (`setsid -f`) closer, then `SIGTERM` `agy` (~0.25s clean exit).
   The fallback `{"terminationBehavior":"terminate"}` after `sleep 2` prevents
   `q` from reaching the model if `SIGTERM` ever didn't land.
4. The closer matches `claude/.claude/hooks/q-quit.sh`:
   - in tmux, last pane: `tmux detach-client -s <session> -E 'exit 42'`
     immediately, wait for `agy` to exit, then `tmux kill-session`.
   - in tmux, other panes left: wait for `agy`, then `tmux kill-pane`.
   - no tmux: after 0.05s (`agy` exits its TUI ~1–2 ms after `SIGTERM` and catches `SIGHUP`), `SIGHUP` the session-leader shell so kitty closes immediately while `agy` finishes LS/MCP teardown in the background.

## Testing

**Never pipe `{"lastUserInput":"q"}` into `q-quit.sh` from inside an `agy`
session.** It walks up `/proc` and kills that session.

Use `test/q-quit-test.sh` instead. It runs a throwaway `agy` in its own private
tmux server and in its own pty, types `q`, and verifies the exit behavior.
