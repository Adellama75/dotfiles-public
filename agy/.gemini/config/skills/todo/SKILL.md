---
name: todo
description: This session's steps in a live side pane (~/.cache/todo/<conversationId>.md). Use when Ada types "/todo [what for | ids to tick | off]" or asks to open/update the session todo pane.
---

# /todo — session steps in a side pane

Each session keeps its own markdown checklist at `~/.cache/todo/<conversationId>.md` (use the exact path provided by the `agy-todo` hook or your current `Conversation ID`). A live side pane beside `agy` rereads the file automatically, shows progress and `needs you:` highlights, and auto-folds finished steps when the list would scroll.

## Commands (handled automatically by the hook)
- `/todo` — opens the side pane (and writes a list if none exists yet)
- `/todo <what for>` — opens the side pane and writes/rewrites the list for that goal
- `/todo 3` / `/todo T3 T5` / `/todo t3 done` — ticks or reopens steps immediately
- `/todo off` / `/todo close` — closes the side pane

## File format
- One step per line: `- [ ] T1 text` (open), `- [~] T1 text` (doing now), `- [x] T1 text` (done).
- IDs `T1`, `T2`, ... are never reused (a problem sheet keeps its own question numbers, e.g. `Q3`).
- `## Heading` groups steps; `## Later` is shown muted and excluded from the progress count.
- Two spaces of indent make a sub-step; a plain `- text` line is a note.
- Ownership prefixes on stepped lists:
  - `you:` — Ada's steps (highlighted pink; triggers the `needs you:` banner when active).
  - `claude:` / `codex:` / `sol:` / `partner:` — partner-model steps (highlighted orange).
  - No prefix — this agent's own steps (highlighted blue).
- Pick-from lists (study, open choices): put `mode: pick` on the first line (~5 small standalone items, no order, no progress bar).
- Never put times, durations, estimates, or paces on any list.
- Only this session's job goes on the list (nothing pulled in from `td.md` or other task lists).

## Keeping it current
- Mark a step doing (`[~]`) when work starts (several at once when running in parallel; mark a `you:` step `[~]` when it is Ada's turn).
- Tick it `[x]` immediately when done (including when she says "T3 done").
- Revert any waiting step from `[~]` back to `[ ]` — never leave a stopped step doing.
- Add new steps that come up; never delete done steps and never hand-fold them (the pane folds done steps automatically). Move any still-needed note (a link, a decision) off a done step onto an open one.
- After writing or updating the list, confirm in one line — do not repeat the list or routine ticks in your reply, and name steps by their words rather than only their ID.
