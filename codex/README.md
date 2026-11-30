# codex stow package: Codex CLI hooks

Stows global hook scripts into `~/.codex/hooks/` (`q-quit.sh` and `register-hooks.sh`).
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
- `.codex/hooks/register-hooks.sh`: merges `q-quit.sh` into `~/.codex/hooks.json`
  idempotently with `jq`.
- `test/q-quit-test.sh`: end-to-end tests (not stowed; see `.stow-local-ignore`).
