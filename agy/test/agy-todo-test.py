#!/usr/bin/env python3
"""Unit and live-tmux integration tests for agy-todo."""
from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

BIN_PATH = Path(__file__).resolve().parents[2] / "bin" / ".local" / "bin" / "agy-todo"
HOOK_SH = Path(__file__).resolve().parents[1] / ".gemini" / "config" / "hooks" / "agy-todo.sh"

ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")


def strip_ansi(s: str) -> str:
    return ANSI_RE.sub("", s)


def load_module():
    import sys
    loader = importlib.machinery.SourceFileLoader("agy_todo", str(BIN_PATH))
    spec = importlib.util.spec_from_loader("agy_todo", loader)
    assert spec is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["agy_todo"] = mod
    loader.exec_module(mod)
    return mod


M = load_module()


class CoreLogicTests(unittest.TestCase):
    def test_expand_and_ranges(self):
        self.assertEqual(M.expand("T1-T3, T5, Q2-4"), ["T1", "T2", "T3", "T5", "Q2", "Q3", "Q4"])
        self.assertEqual(M.ranges(["T5", "T1", "T3", "T2", "Q4", "Q2", "Q3"]), "T1-T3, T5, Q2-Q4")

    def test_parse_and_tick(self):
        raw = "\n".join([
            "## Setup",
            "- [ ] T1 First step",
            "- [~] T2 you: Check output",
            "- [x] T3 Already done",
            "- [x] T4-T6: folded batch",
            "  - [ ] T7 Sub-step",
            "- a note",
        ])
        items = M.parse(raw)
        self.assertEqual([(i.kind, i.id, i.depth) for i in items], [
            ("head", "", 0),
            ("todo", "T1", 0),
            ("doing", "T2", 0),
            ("done", "T3", 0),
            ("done", "T4-T6", 0),
            ("todo", "T7", 1),
            ("note", "", 0),
        ])
        after, said = M.tick(raw, ["1", "t2", "T3", "5", "99"])
        self.assertEqual(said, [
            "T1 done",
            "T2 done",
            "T3 reopened",
            "5: done, on a folded line",
            "99: no such step",
        ])
        lines = after.split("\n")
        self.assertEqual(lines[1], "- [x] T1 First step")
        self.assertEqual(lines[2], "- [x] T2 you: Check output")
        self.assertEqual(lines[3], "- [ ] T3 Already done")

    def test_fold_text(self):
        raw = "\n".join([
            "## Build",
            "- [x] T1 Done one",
            "- note under done",
            "- [~] T2 Active",
            "- note under active",
            "## Later",
            "- [ ] T3 Later item",
        ])
        self.assertEqual(M.fold_text(raw), "\n".join([
            "## Build",
            "- [~] T2 Active",
            "- note under active",
            "- [x] T1 (1 done, folded to one line here; the file keeps every step)",
            "## Later",
            "- [ ] T3 Later item",
        ]))

    def test_render_features_and_auto_fold(self):
        raw = "\n".join([
            "## Phase 1",
            "- [x] T1 Done step one",
            "- [x] T2 Done step two",
            "## Phase 2",
            "- [~] T3 you: Approve deployment",
            "- [ ] T4 claude: Verify logs",
            "## Later",
            "- [ ] T5 Clean up",
        ])
        lines = [strip_ansi(l) for l in M.render_lines(raw, cols=46, rows=30)]
        joined = "\n".join(lines)
        self.assertIn("2/4 done", joined)
        self.assertIn("needs you: T3 Approve deployment", joined)
        self.assertIn("✓ Phase 1 · 2 done", joined)
        self.assertIn("Later", joined)
        # Every rendered line is exact width (46).
        for l in lines:
            self.assertEqual(M.display_width(l), 46)

        # Short height forces done steps to fold into one line.
        long_raw = "\n".join([f"- [x] T{i} Finished step {i}" for i in range(1, 10)] + ["- [ ] T10 Open step"])
        folded_joined = "\n".join(strip_ansi(l) for l in M.render_lines(long_raw, cols=46, rows=12))
        self.assertIn("✓ 9 done · T1-T9", folded_joined)
        self.assertIn("Open step", folded_joined)

    def test_hide_later_and_label_header(self):
        raw = "\n".join([
            "hide: later",
            "## Tomorrow",
            "- [ ] T13 you: Go to Target",
            "## Later",
            "- [ ] T2 you: Make campaign levels",
        ])
        hidden_lines = [strip_ansi(l) for l in M.render_lines(raw, cols=46, rows=20, label="td.md")]
        hidden_joined = "\n".join(hidden_lines)
        self.assertIn("TODO · td.md", hidden_joined)
        self.assertIn("Go to Target", hidden_joined)
        self.assertNotIn("Make campaign levels", hidden_joined)
        self.assertNotIn("Later", hidden_joined)
        for l in hidden_lines:
            self.assertEqual(M.display_width(l), 46)

        shown_joined = "\n".join(strip_ansi(l) for l in M.render_lines(raw, cols=46, rows=20, label="td.md", show_later=True))
        self.assertIn("Make campaign levels", shown_joined)
        # Very long label truncates cleanly to exact column width.
        long_lbl = [strip_ansi(l) for l in M.render_lines(raw, cols=30, rows=20, label="very-long-persistent-todo-name.md")]
        for l in long_lbl:
            self.assertEqual(M.display_width(l), 30)
        self.assertIn("…", long_lbl[0])


class HookTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="agy-todo-test-"))
        self.orig_dirs = (M.TODO_DIR, M.STATE_DIR, M.PANE_DIR, M.LINK_DIR, M.DAILY_TODO)
        M.TODO_DIR = self.tmp
        M.STATE_DIR = self.tmp / ".state"
        M.PANE_DIR = self.tmp / ".panes"
        M.LINK_DIR = self.tmp / ".links"
        M.DAILY_TODO = self.tmp / "external" / "td.md"
        M.DAILY_TODO.parent.mkdir(parents=True, exist_ok=True)

    def tearDown(self):
        M.TODO_DIR, M.STATE_DIR, M.PANE_DIR, M.LINK_DIR, M.DAILY_TODO = self.orig_dirs
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_preinvocation_commands_and_sync(self):
        cid = "conv-test-1"
        # /todo pack -> injects instructions without terminating
        r = M.handle_hook({
            "conversationId": cid,
            "hookEventName": "PreInvocation",
            "invocationNum": 0,
            "lastUserInput": "/todo pack for NYC",
        })
        self.assertNotIn("terminationBehavior", r)
        msg = r["injectSteps"][0]["systemMessage"]["systemMessage"]
        self.assertIn(str(self.tmp / f"{cid}.md"), msg)
        self.assertIn("pack for NYC", msg)

        # Agent writes file
        todo_path = self.tmp / f"{cid}.md"
        todo_path.write_text("- [ ] T1 Pack passport\n- [ ] T2 you: Check chargers\n")

        # PostToolUse marks it told so next prompt doesn't redundantly re-inject
        r_post = M.handle_hook({
            "conversationId": cid,
            "hookEventName": "PostToolUse",
            "toolCall": {"name": "write_file", "args": {"Path": str(todo_path)}},
        })
        self.assertEqual(r_post, {})

        # /todo 1 ticks immediately and terminates cleanly
        r_tick = M.handle_hook({
            "conversationId": cid,
            "hookEventName": "PreInvocation",
            "invocationNum": 0,
            "lastUserInput": "/todo 1",
        })
        self.assertEqual(r_tick["terminationBehavior"], "terminate")
        self.assertEqual(r_tick["injectSteps"][0]["systemMessage"]["metadata"]["user_markdown"], "T1 done")
        self.assertIn("- [x] T1 Pack passport", todo_path.read_text())

        # Next normal prompt injects the user tick note + updated list
        r_next = M.handle_hook({
            "conversationId": cid,
            "hookEventName": "PreInvocation",
            "invocationNum": 0,
            "lastUserInput": "what next?",
        })
        next_msg = r_next["injectSteps"][0]["systemMessage"]["systemMessage"]
        self.assertIn("She changed the todo list herself with /todo 1: T1 done.", next_msg)
        self.assertIn("- [x] T1 Pack passport", next_msg)

        # /todo off closes cleanly
        r_off = M.handle_hook({
            "conversationId": cid,
            "hookEventName": "PreInvocation",
            "invocationNum": 0,
            "lastUserInput": "/todo off",
        })
        self.assertEqual(r_off["terminationBehavior"], "terminate")
        self.assertEqual(r_off["injectSteps"][0]["systemMessage"]["metadata"]["user_markdown"], "todo pane closed")

        # Subagent is ignored
        r_sub = M.handle_hook({
            "conversationId": "sub-1",
            "rootConversationId": cid,
            "hookEventName": "PreInvocation",
            "invocationNum": 0,
            "lastUserInput": "/todo off",
        })
        self.assertEqual(r_sub, {})

    def test_pin_daily_at_path_later_and_handover(self):
        self.assertNotEqual(M.FORMAT, M.PERSISTENT_FORMAT)
        M.DAILY_TODO.write_text("## Tomorrow\n- [ ] T13 you: Go to Target\n\n## Later\n- [ ] T2 you: Shelved\n")

        cid = "conv-pin-1"
        # /todo daily pins td.md and terminates quietly when file already has content
        r_pin = M.handle_hook({
            "conversationId": cid,
            "hookEventName": "PreInvocation",
            "invocationNum": 0,
            "lastUserInput": "/todo daily",
        })
        self.assertEqual(r_pin["terminationBehavior"], "terminate")
        self.assertEqual(r_pin["injectSteps"][0]["systemMessage"]["metadata"]["user_markdown"], "todo: pinned to td.md")
        self.assertEqual(M.todo_file_for(cid), M.DAILY_TODO.resolve())

        # Regular prompt injects persistent header & PERSISTENT_FORMAT
        r_sync = M.handle_hook({
            "conversationId": cid,
            "hookEventName": "PreInvocation",
            "invocationNum": 0,
            "lastUserInput": "what is left?",
        })
        sync_msg = r_sync["injectSteps"][0]["systemMessage"]["systemMessage"]
        self.assertIn("pinned to persistent todo list", sync_msg)
        self.assertIn("never wipe unrelated tasks", sync_msg)
        self.assertIn("Go to Target", sync_msg)

        # /todo later toggles hide: later on and off
        r_hide = M.handle_hook({
            "conversationId": cid,
            "hookEventName": "PreInvocation",
            "invocationNum": 0,
            "lastUserInput": "/todo later",
        })
        self.assertEqual(r_hide["injectSteps"][0]["systemMessage"]["metadata"]["user_markdown"], "todo: hiding Later")
        self.assertTrue(M.DAILY_TODO.read_text().startswith("hide: later"))

        r_show = M.handle_hook({
            "conversationId": cid,
            "hookEventName": "PreInvocation",
            "invocationNum": 0,
            "lastUserInput": "/todo later",
        })
        self.assertEqual(r_show["injectSteps"][0]["systemMessage"]["metadata"]["user_markdown"], "todo: showing Later")
        self.assertFalse(M.DAILY_TODO.read_text().startswith("hide: later"))

        # /todo 13 ticks td.md directly
        r_tick = M.handle_hook({
            "conversationId": cid,
            "hookEventName": "PreInvocation",
            "invocationNum": 0,
            "lastUserInput": "/todo 13",
        })
        self.assertEqual(r_tick["injectSteps"][0]["systemMessage"]["metadata"]["user_markdown"], "T13 done")
        self.assertIn("- [x] T13 you: Go to Target", M.DAILY_TODO.read_text())

        # /todo local detaches back to session-local file
        r_local = M.handle_hook({
            "conversationId": cid,
            "hookEventName": "PreInvocation",
            "invocationNum": 0,
            "lastUserInput": "/todo local",
        })
        self.assertEqual(r_local["injectSteps"][0]["systemMessage"]["metadata"]["user_markdown"], "todo: switched to session list")
        self.assertEqual(M.todo_file_for(cid), self.tmp / f"{cid}.md")

        # TODO_FILE handover: persistent file carries across multiple conversations;
        # session-local file binds only to the first conversation in the process.
        orig_env = os.environ.get("TODO_FILE")
        try:
            os.environ["TODO_FILE"] = str(M.DAILY_TODO)
            r_h1 = M.handle_hook({
                "conversationId": "conv-env-1",
                "hookEventName": "PreInvocation",
                "invocationNum": 0,
                "lastUserInput": "carry on",
            })
            self.assertIn("Go to Target", r_h1["injectSteps"][0]["systemMessage"]["systemMessage"])
            self.assertEqual(M.todo_file_for("conv-env-1"), M.DAILY_TODO.resolve())

            sess_src = self.tmp / "old-claude-sid.md"
            sess_src.write_text("- [ ] T1 Finish deploy\n")
            os.environ["TODO_FILE"] = str(sess_src)
            M.handle_hook({
                "conversationId": "conv-sess-1",
                "hookEventName": "PreInvocation",
                "invocationNum": 0,
                "lastUserInput": "carry on",
            })
            self.assertEqual(M.todo_file_for("conv-sess-1"), sess_src.resolve())
            M.handle_hook({
                "conversationId": "conv-sess-2",
                "hookEventName": "PreInvocation",
                "invocationNum": 0,
                "lastUserInput": "fresh task",
            })
            self.assertEqual(M.todo_file_for("conv-sess-2"), self.tmp / "conv-sess-2.md")
        finally:
            if orig_env is None:
                os.environ.pop("TODO_FILE", None)
            else:
                os.environ["TODO_FILE"] = orig_env

        # /todo daily standup prep is normal prose, NOT a pin command
        self.assertIsNone(M.parse_pin_command("daily standup prep", self.tmp))
        self.assertEqual(M.parse_pin_command("@notes/plan.md fix bug", self.tmp), ("pin", (self.tmp / "notes/plan.md").resolve(), "fix bug"))

    def test_sibling_pane_adoption_on_new_conversation(self):
        M.DAILY_TODO.write_text("## Tomorrow\n- [ ] T13 you: Go to Target\n")
        fake_pid = 999999
        orig_find = M.find_agy_pid
        orig_alive = M.pane_is_alive
        closed_sids: list[str] = []
        orig_close = M.close_pane
        try:
            M.find_agy_pid = lambda: fake_pid
            M.pane_is_alive = lambda info: True
            M.close_pane = lambda sid: (closed_sids.append(sid), M.pane_state_path(sid).unlink(missing_ok=True), True)[2]

            # 1. Persistent sibling pane transfers in place without closing.
            M.save_json(M.pane_state_path("old-daily"), {
                "backend": "kitty",
                "target": "99",
                "agy_pid": fake_pid,
                "file": str(M.DAILY_TODO),
                "persistent": True,
            })
            r = M.handle_hook({
                "conversationId": "new-daily",
                "hookEventName": "PreInvocation",
                "invocationNum": 0,
                "lastUserInput": "hello",
            })
            self.assertEqual(closed_sids, [])
            self.assertFalse(M.pane_state_path("old-daily").exists())
            self.assertTrue(M.pane_state_path("new-daily").exists())
            self.assertEqual(M.todo_file_for("new-daily"), M.DAILY_TODO.resolve())
            self.assertIn("Go to Target", r["injectSteps"][0]["systemMessage"]["systemMessage"])

            # 2. Stale non-persistent session pane is closed automatically.
            M.pane_state_path("new-daily").unlink(missing_ok=True)
            stale_file = self.tmp / "old-coding.md"
            stale_file.write_text("- [ ] T1 Old bug\n")
            M.save_json(M.pane_state_path("old-coding"), {
                "backend": "kitty",
                "target": "100",
                "agy_pid": fake_pid,
                "file": str(stale_file),
                "persistent": False,
            })
            r2 = M.handle_hook({
                "conversationId": "new-fresh",
                "hookEventName": "PreInvocation",
                "invocationNum": 0,
                "lastUserInput": "brand new chat",
            })
            self.assertEqual(closed_sids, ["old-coding"])
            self.assertEqual(r2, {})
        finally:
            M.find_agy_pid = orig_find
            M.pane_is_alive = orig_alive
            M.close_pane = orig_close

    def test_bash_wrapper_fast_paths(self):
        # invocationNum: 1 returns {} immediately
        out = subprocess.check_output(
            ["bash", str(HOOK_SH)],
            input=json.dumps({"conversationId": "nope", "hookEventName": "PreInvocation", "invocationNum": 1, "lastUserInput": "hi"}),
            text=True,
        )
        self.assertEqual(json.loads(out), {})
        # PostToolUse for unrelated file returns {}
        out2 = subprocess.check_output(
            ["bash", str(HOOK_SH)],
            input=json.dumps({"conversationId": "nope", "hookEventName": "PostToolUse", "toolCall": {"name": "write_file", "args": {"Path": "/tmp/foo.txt"}}}),
            text=True,
        )
        self.assertEqual(json.loads(out2), {})


class TmuxIntegrationTest(unittest.TestCase):
    def test_tmux_split_live_render_and_close(self):
        if not shutil.which("tmux"):
            self.skipTest("tmux not installed")
        sock = f"agy-todo-test-{os.getpid()}"
        tmp = Path(tempfile.mkdtemp(prefix="agy-todo-tmux-"))
        conv = f"tmux-test-{os.getpid()}"
        todo_dir = Path.home() / ".cache" / "todo"
        todo_dir.mkdir(parents=True, exist_ok=True)
        todo_file = todo_dir / f"{conv}.md"
        try:
            todo_file.write_text("## Demo\n- [x] T1 Boot\n- [~] T2 you: Review pane\n")
            subprocess.check_call(
                ["tmux", "-L", sock, "-f", "/dev/null", "new-session", "-d", "-x", "120", "-y", "30", "sleep 30"]
            )
            pane_id = subprocess.check_output(
                ["tmux", "-L", sock, "display-message", "-p", "#{pane_id}"], text=True
            ).strip()
            tmux_socket = subprocess.check_output(
                ["tmux", "-L", sock, "display-message", "-p", "#{socket_path}"], text=True
            ).strip()
            env = dict(os.environ)
            env["TMUX"] = f"{tmux_socket},1,0"
            env["TMUX_PANE"] = pane_id

            # Open pane via agy-todo open (explicitly passing --agy-pid of sleep? skip agy_pid so interactive check passes)
            subprocess.check_call([str(BIN_PATH), "open", "--session", conv], env=env)
            panes = subprocess.check_output(
                ["tmux", "-L", sock, "list-panes", "-F", "#{pane_id} #{pane_width} #{@agy_todo_for}"], text=True
            ).strip().splitlines()
            self.assertEqual(len(panes), 2, f"expected 2 panes, got: {panes}")
            todo_pane_line = [p for p in panes if p.endswith(f" {pane_id}")]
            self.assertEqual(len(todo_pane_line), 1, f"expected tagged todo pane in {panes}")
            todo_pane_id, width_str, _ = todo_pane_line[0].split()
            self.assertEqual(int(width_str), 46)

            # Wait up to 3s for render to appear
            captured = ""
            for _ in range(30):
                captured = subprocess.check_output(
                    ["tmux", "-L", sock, "capture-pane", "-p", "-t", todo_pane_id], text=True
                )
                if "needs you: T2 Review pane" in captured:
                    break
                time.sleep(0.1)
            self.assertIn("1/2 done", captured)
            self.assertIn("needs you: T2 Review pane", captured)

            # Update file and verify live refresh
            subprocess.check_call([str(BIN_PATH), "tick", "--file", str(todo_file), "2"], stdout=subprocess.DEVNULL)
            for _ in range(30):
                captured = subprocess.check_output(
                    ["tmux", "-L", sock, "capture-pane", "-p", "-t", todo_pane_id], text=True
                )
                if "all done, this session can close" in captured:
                    break
                time.sleep(0.1)
            self.assertIn("2/2 done", captured)
            self.assertIn("all done, this session can close", captured)

            # Close pane cleanly
            subprocess.check_call([str(BIN_PATH), "close", "--session", conv], env=env)
            time.sleep(0.2)
            panes_after = subprocess.check_output(
                ["tmux", "-L", sock, "list-panes", "-F", "#{pane_id}"], text=True
            ).strip().splitlines()
            self.assertEqual(len(panes_after), 1)
        finally:
            subprocess.run(["tmux", "-L", sock, "kill-server"], capture_output=True)
            todo_file.unlink(missing_ok=True)
            (todo_dir / ".panes" / f"{conv}.json").unlink(missing_ok=True)
            (todo_dir / ".state" / f"{conv}.json").unlink(missing_ok=True)
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
