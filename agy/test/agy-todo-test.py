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


class HookTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="agy-todo-test-"))
        self.orig_dirs = (M.TODO_DIR, M.STATE_DIR, M.PANE_DIR)
        M.TODO_DIR = self.tmp
        M.STATE_DIR = self.tmp / ".state"
        M.PANE_DIR = self.tmp / ".panes"

    def tearDown(self):
        M.TODO_DIR, M.STATE_DIR, M.PANE_DIR = self.orig_dirs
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
