#!/usr/bin/env python3
"""codex-fast-proxy — local Unix-socket WebSocket proxy for instant Codex `q` quit and `d` detach.

Codex runs step_preparation (MCP/tool/plugin/world-state setup, 0.35–1.5+ s) BEFORE firing
UserPromptSubmit hooks. Under the shared app-server daemon, however, the TUI sends `turn/start`
over the local Unix socket within ~2 ms of Enter.

This lightweight per-CODEX_HOME proxy sits between the Codex TUI (`codex --remote=unix://...`)
and the managed daemon (`~/.codex/app-server-control/app-server-control.sock`):
  - Identifies the exact TUI process via SO_PEERCRED (no `ss -xp`, no 8 s atime heuristic, no
    two-window ambiguity).
  - Strips WebSocket compression negotiation headers so C->S frames stay plain UTF-8 JSON.
  - Intercepts bare `q` (on `turn/start` or `turn/steer`): drops the request before it reaches the
    daemon, detaches/closes the terminal immediately, and SIGTERMs the TUI (~15 ms total).
  - Intercepts bare `d` / `detach` / `/detach` (on `turn/start` inside tmux or local kitty):
    detaches immediately and sends a clean synthetic turn completion so the TUI returns to idle.
  - Streams every other frame (including large images/files) byte-for-byte untouched in O(1) RAM.
  - Supports zero-downtime upgrades via SIGUSR1 (unlinks socket, drains existing TUIs, exits).

Usage:
  codex-fast-proxy.py --ensure [--codex-bin PATH]   ensure running, print socket path
  codex-fast-proxy.py --serve  [--codex-bin PATH]   run server in foreground
  codex-fast-proxy.py --stop                        stop running proxy for CODEX_HOME
"""
from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import re
import shutil
import signal
import socket
import struct
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any

HEADLESS_SUBCMDS = frozenset({
    "app-server", "exec", "e", "review", "mcp", "plugin", "queue", "login", "logout",
    "cloud", "debug", "sandbox", "doctor", "update", "features", "completion",
    "exec-server", "remote-control", "apply", "a", "archive", "delete", "unarchive",
    "migrate-rollouts", "migrate-nfs-db", "help",
})
SHELLS = frozenset({"bash", "zsh", "sh", "dash", "fish"})
STRIP_HDR_RE = re.compile(
    rb"(?im)^(x-codex-app-server-compression|sec-websocket-extensions):[^\r\n]*\r\n"
)
MAX_INSPECT_PAYLOAD = 4096


def script_version() -> str:
    try:
        data = Path(__file__).resolve().read_bytes()
        return hashlib.sha256(data).hexdigest()[:16]
    except OSError:
        return "0"


def resolve_codex_home() -> Path:
    raw = os.environ.get("CODEX_HOME") or os.path.join(os.path.expanduser("~"), ".codex")
    return Path(os.path.realpath(raw))


def runtime_paths(codex_home: Path) -> tuple[Path, Path, Path, Path, Path]:
    uid = os.getuid()
    sock_dir = Path(f"/tmp/codex-daemon-{uid}")
    digest = hashlib.sha256(str(codex_home).encode("utf-8")).hexdigest()[:16]
    sock_path = sock_dir / f"fast-proxy-{digest}.sock"
    lock_path = sock_dir / f"fast-proxy-{digest}.lock"
    ctrl_dir = codex_home / "app-server-control"
    state_path = ctrl_dir / "fast-proxy.state"
    upstream_sock = ctrl_dir / "app-server-control.sock"
    return sock_dir, sock_path, lock_path, state_path, upstream_sock


def ensure_private_dir(path: Path) -> None:
    path.mkdir(parents=True, exist_ok=True)
    st = os.lstat(path)
    if st.st_uid != os.getuid() or not os.path.isdir(path) or os.path.islink(path):
        raise RuntimeError(f"unsafe runtime dir: {path}")
    if (st.st_mode & 0o777) != 0o700:
        os.chmod(path, 0o700)


def read_state(state_path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    try:
        for line in state_path.read_text(encoding="utf-8").splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                out[k.strip()] = v.strip()
    except OSError:
        pass
    return out


def write_state(state_path: Path, pid: int, sock_path: Path, ver: str) -> None:
    state_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = state_path.with_name(f".{state_path.name}.{pid}.tmp")
    tmp.write_text(f"pid={pid}\nsock={sock_path}\nver={ver}\n", encoding="utf-8")
    os.chmod(tmp, 0o600)
    os.replace(tmp, state_path)


def pid_alive(pid: int) -> bool:
    if pid <= 1:
        return False
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def is_our_proxy_pid(pid: int) -> bool:
    if not pid_alive(pid):
        return False
    try:
        cmdline = Path(f"/proc/{pid}/cmdline").read_bytes()
        return b"codex-fast-proxy.py" in cmdline
    except OSError:
        return False


def can_connect(sock_path: Path, timeout: float = 0.25) -> bool:
    if not sock_path.exists():
        return False
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        s.connect(str(sock_path))
        return True
    except OSError:
        return False
    finally:
        s.close()


# --- Process & terminal inspection for SO_PEERCRED peer -----------------------

def is_interactive_codex_tui(pid: int) -> bool:
    try:
        exe = os.readlink(f"/proc/{pid}/exe")
    except OSError:
        return False
    if exe.endswith(" (deleted)"):
        exe = exe[: -len(" (deleted)")]
    if os.path.basename(exe) != "codex":
        return False
    try:
        fd0 = os.readlink(f"/proc/{pid}/fd/0")
    except OSError:
        return False
    if not fd0.startswith("/dev/pts/"):
        return False
    try:
        args = [a for a in Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0") if a]
    except OSError:
        return False
    for a in args[1:]:
        s = a.decode("utf-8", "replace")
        if s == "--":
            break
        if s in HEADLESS_SUBCMDS:
            return False
    return True


def read_proc_env(pid: int) -> dict[str, str]:
    want = {
        "TMUX", "TMUX_PANE", "KITTY_WINDOW_ID", "KITTY_LISTEN_ON",
        "KITTY_PID", "SSH_CONNECTION", "SSH_CLIENT",
    }
    env: dict[str, str] = {}
    try:
        raw = Path(f"/proc/{pid}/environ").read_bytes()
    except OSError:
        return env
    for item in raw.split(b"\0"):
        if b"=" not in item:
            continue
        k_b, v_b = item.split(b"=", 1)
        k = k_b.decode("utf-8", "replace")
        if k in want and v_b:
            env[k] = v_b.decode("utf-8", "replace")
    return env


def read_shell_leader(pid: int) -> int | None:
    try:
        stat = Path(f"/proc/{pid}/stat").read_text(encoding="utf-8", errors="replace")
        rest = stat[stat.rfind(")") + 2 :].split()
        leader = int(rest[3])  # field 6 (session id)
        if leader <= 1:
            return None
        comm = Path(f"/proc/{leader}/comm").read_text(encoding="utf-8", errors="replace").strip()
        return leader if comm in SHELLS else None
    except (OSError, ValueError, IndexError):
        return None


def peer_exe_path(pid: int) -> str | None:
    try:
        exe = os.readlink(f"/proc/{pid}/exe")
    except OSError:
        return None
    if exe.endswith(" (deleted)"):
        exe = exe[: -len(" (deleted)")]
    return exe if os.path.isfile(exe) and os.access(exe, os.X_OK) else None


def tmux_base_cmd(env: dict[str, str]) -> list[str]:
    tmux = shutil.which("tmux")
    if not tmux:
        return []
    tmux_env = env.get("TMUX", "")
    sock = tmux_env.split(",", 1)[0] if tmux_env else ""
    return [tmux, "-S", sock] if sock else [tmux]


def run_cmd(cmd: list[str], timeout: float = 3.0) -> tuple[int, str]:
    try:
        res = subprocess.run(
            cmd,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        return res.returncode, res.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return 1, ""


def wait_pid_exit(pid: int, timeout: float, step: float = 0.01) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if not pid_alive(pid):
            return True
        time.sleep(step)
    return not pid_alive(pid)


def close_tui_and_terminal(pid: int) -> None:
    """Close the TUI's terminal cleanly and quickly (matching q-quit.sh contract)."""
    env = read_proc_env(pid)
    pane = env.get("TMUX_PANE", "")
    tcmd = tmux_base_cmd(env) if pane else []
    if pane and tcmd:
        rc, sid = run_cmd([*tcmd, "display-message", "-p", "-t", pane, "#{session_id}"])
        if rc == 0 and sid:
            rc2, panes_out = run_cmd([*tcmd, "list-panes", "-s", "-t", sid])
            pane_count = len(panes_out.splitlines()) if rc2 == 0 and panes_out else 1
            if pane_count <= 1:
                # Single pane: detach client with exit 42 right away (closes kitty via cumin-shell).
                run_cmd([*tcmd, "detach-client", "-s", sid, "-E", "exit 42"])
                try:
                    os.kill(pid, signal.SIGTERM)
                except OSError:
                    pass
                if not wait_pid_exit(pid, 2.0, 0.01):
                    try:
                        os.kill(pid, signal.SIGHUP)
                    except OSError:
                        pass
                run_cmd([*tcmd, "kill-session", "-t", sid])
                return
            # Multiple panes: wait briefly for TUI clean exit (~15 ms), then kill only its pane.
            try:
                os.kill(pid, signal.SIGTERM)
            except OSError:
                pass
            if not wait_pid_exit(pid, 0.5, 0.01):
                try:
                    os.kill(pid, signal.SIGHUP)
                except OSError:
                    pass
            run_cmd([*tcmd, "kill-pane", "-t", pane])
            return

    leader = read_shell_leader(pid)
    try:
        os.kill(pid, signal.SIGTERM)
    except OSError:
        pass
    if leader:
        # Daemon client TUI exits in ~15 ms; wait briefly then SIGHUP the owning shell so kitty closes.
        wait_pid_exit(pid, 0.15, 0.005)
        try:
            os.kill(leader, signal.SIGHUP)
        except OSError:
            pass


def try_detach_terminal(pid: int) -> bool:
    """Detach tmux or local kitty window immediately. Returns True if detached."""
    env = read_proc_env(pid)
    pane = env.get("TMUX_PANE", "")
    tcmd = tmux_base_cmd(env) if pane else []
    if pane and tcmd:
        rc, sid = run_cmd([*tcmd, "display-message", "-p", "-t", pane, "#{session_id}"])
        if rc == 0 and sid:
            run_cmd([*tcmd, "detach-client", "-s", sid])
            return True

    wid = env.get("KITTY_WINDOW_ID", "")
    if wid and not (env.get("SSH_CONNECTION") or env.get("SSH_CLIENT")):
        kbg = shutil.which("kitty-bg") or os.path.expanduser("~/.local/bin/kitty-bg")
        if os.path.isfile(kbg) and os.access(kbg, os.X_OK):
            cmd = [kbg]
            if env.get("KITTY_LISTEN_ON"):
                cmd += ["--to", env["KITTY_LISTEN_ON"]]
            cmd += ["push", wid]
            rc, _ = run_cmd(cmd)
            if rc == 0:
                return True
    return False


# --- WebSocket framing helpers ------------------------------------------------

def encode_ws_text(payload: bytes) -> bytes:
    n = len(payload)
    if n < 126:
        return bytes([0x81, n]) + payload
    if n < 65536:
        return bytes([0x81, 126]) + struct.pack("!H", n) + payload
    return bytes([0x81, 127]) + struct.pack("!Q", n) + payload


def parse_ws_header(buf: bytearray) -> tuple[bool, int, bool, int, int] | None:
    """Return (fin, opcode, masked, hdr_len, payload_len) or None if header incomplete."""
    n = len(buf)
    if n < 2:
        return None
    b0 = buf[0]
    b1 = buf[1]
    fin = bool(b0 & 0x80)
    op = b0 & 0x0F
    masked = bool(b1 & 0x80)
    plen = b1 & 0x7F
    off = 2
    if plen == 126:
        if n < 4:
            return None
        plen = struct.unpack("!H", buf[2:4])[0]
        off = 4
    elif plen == 127:
        if n < 10:
            return None
        plen = struct.unpack("!Q", buf[2:10])[0]
        off = 10
    hdr_len = off + (4 if masked else 0)
    if n < hdr_len:
        return None
    return fin, op, masked, hdr_len, plen


def extract_shortcut_command(pay: bytes) -> tuple[str, Any, str] | None:
    """If pay is a bare q or d/detach//detach turn request, return (cmd, req_id, thread_id)."""
    if not pay or (b'"turn/start"' not in pay and b'"turn/steer"' not in pay):
        return None
    try:
        msg = json.loads(pay)
    except ValueError:
        return None
    if not isinstance(msg, dict):
        return None
    method = msg.get("method")
    if method not in ("turn/start", "turn/steer"):
        return None
    params = msg.get("params")
    if not isinstance(params, dict):
        return None
    inp = params.get("input")
    if not isinstance(inp, list) or len(inp) != 1 or not isinstance(inp[0], dict):
        return None
    item = inp[0]
    if item.get("type") != "text" or item.get("text_elements"):
        return None
    txt = str(item.get("text") or "").strip()
    if txt == "q":
        return "q", msg.get("id"), str(params.get("threadId") or "")
    if method == "turn/start" and txt in ("d", "detach", "/detach"):
        return "d", msg.get("id"), str(params.get("threadId") or "")
    return None


def synthetic_turn_done_frames(req_id: Any, thread_id: str) -> bytes:
    now = int(time.time())
    turn_id = f"01a00000-0000-7000-8000-{int(time.time_ns() & 0xFFFFFFFFFFFF):012x}"
    base_turn = {
        "id": turn_id,
        "rootTurnId": turn_id,
        "items": [],
        "itemsView": "notLoaded",
        "error": None,
        "startedAt": None,
        "completedAt": None,
        "durationMs": None,
    }
    msgs = [
        {"id": req_id, "result": {"turn": {**base_turn, "status": "inProgress"}}},
        {
            "method": "turn/started",
            "params": {"threadId": thread_id, "turn": {**base_turn, "status": "inProgress", "startedAt": now}},
        },
        {
            "method": "turn/completed",
            "params": {
                "threadId": thread_id,
                "turn": {**base_turn, "status": "completed", "startedAt": now, "completedAt": now, "durationMs": 0},
            },
        },
    ]
    return b"".join(encode_ws_text(json.dumps(m, separators=(",", ":")).encode("utf-8")) for m in msgs)


# --- Proxy Server -------------------------------------------------------------

class FastProxyServer:
    def __init__(self, codex_home: Path, codex_bin: str | None) -> None:
        self.codex_home = codex_home
        self.codex_bin = codex_bin
        self.sock_dir, self.sock_path, self.lock_path, self.state_path, self.upstream_sock = runtime_paths(codex_home)
        self.ver = script_version()
        self.srv: socket.socket | None = None
        self.sock_ino: int | None = None
        self.stop_mode: str | None = None  # "drain" (SIGUSR1) or "now" (SIGTERM/SIGINT)
        self._active = 0
        self._active_lock = threading.Lock()
        self._active_zero = threading.Condition(self._active_lock)
        self._daemon_start_lock = threading.Lock()

    def _connect_upstream(self, peer_pid: int) -> socket.socket:
        def dial(path: Path) -> socket.socket:
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.connect(str(path))
            return s

        try:
            return dial(self.upstream_sock)
        except OSError:
            pass

        # Managed daemon not running yet (or restarting): start it on demand.
        with self._daemon_start_lock:
            try:
                return dial(self.upstream_sock)
            except OSError:
                pass
            exe = peer_exe_path(peer_pid) or self.codex_bin or shutil.which("codex")
            if not exe:
                raise RuntimeError("codex executable not found for daemon auto-start")
            env = os.environ.copy()
            default_home = os.path.realpath(os.path.expanduser("~/.codex"))
            if str(self.codex_home) == default_home:
                env.pop("CODEX_HOME", None)
            else:
                env["CODEX_HOME"] = str(self.codex_home)
            res = subprocess.run(
                [exe, "app-server", "daemon", "start"],
                env=env,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=30,
            )
            sock_to_try = self.upstream_sock
            if res.returncode == 0 and res.stdout.strip():
                try:
                    sp = json.loads(res.stdout).get("socketPath")
                    if sp:
                        sock_to_try = Path(sp)
                except ValueError:
                    pass
            return dial(sock_to_try)

    def _handle_client(self, cs: socket.socket) -> None:
        with self._active_lock:
            self._active += 1
        us: socket.socket | None = None
        quit_pid: int | None = None
        try:
            creds = cs.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i"))
            peer_pid, peer_uid, _ = struct.unpack("3i", creds)
            if peer_uid != os.getuid():
                return

            # Wait for the HTTP Upgrade request before dialing upstream so empty health probes
            # from --ensure never touch or auto-start the daemon.
            rem = bytearray()
            while True:
                data = cs.recv(65536)
                if not data:
                    return
                rem.extend(data)
                idx = rem.find(b"\r\n\r\n")
                if idx != -1 or len(rem) > 65536:
                    break

            interactive = is_interactive_codex_tui(peer_pid)
            us = self._connect_upstream(peer_pid)
            cs_lock = threading.Lock()
            stop_ev = threading.Event()

            def s2c() -> None:
                try:
                    while not stop_ev.is_set():
                        chunk = us.recv(65536)
                        if not chunk:
                            break
                        with cs_lock:
                            cs.sendall(chunk)
                except OSError:
                    pass
                finally:
                    try:
                        cs.shutdown(socket.SHUT_WR)
                    except OSError:
                        pass

            t_s2c = threading.Thread(target=s2c, daemon=True)
            t_s2c.start()

            idx = rem.find(b"\r\n\r\n")
            if idx != -1:
                hdr = STRIP_HDR_RE.sub(b"", bytes(rem[: idx + 4]))
                us.sendall(hdr)
                del rem[: idx + 4]
            else:
                us.sendall(rem)
                rem.clear()

            in_frag = False
            passthrough_remaining = 0

            while not stop_ev.is_set():
                # Drain any complete / streamable frames currently in `rem`.
                while rem:
                    if passthrough_remaining > 0:
                        take = min(len(rem), passthrough_remaining)
                        us.sendall(rem[:take])
                        del rem[:take]
                        passthrough_remaining -= take
                        continue

                    parsed = parse_ws_header(rem)
                    if parsed is None:
                        break
                    fin, op, masked, hdr_len, plen = parsed

                    # Stream large frames or non-inspectable frames immediately in O(1) memory.
                    inspectable = interactive and not in_frag and fin and op == 1 and plen <= MAX_INSPECT_PAYLOAD
                    if not inspectable:
                        if op < 8:
                            if not fin and op != 0:
                                in_frag = True
                            elif fin and op == 0:
                                in_frag = False
                        total = hdr_len + plen
                        take = min(len(rem), total)
                        us.sendall(rem[:take])
                        del rem[:take]
                        passthrough_remaining = total - take
                        continue

                    total = hdr_len + plen
                    if len(rem) < total:
                        break
                    raw = bytes(rem[:total])
                    del rem[:total]

                    if masked:
                        mask = raw[hdr_len - 4 : hdr_len]
                        pay = bytes(b ^ mask[j & 3] for j, b in enumerate(raw[hdr_len:]))
                    else:
                        pay = raw[hdr_len:]

                    action = extract_shortcut_command(pay)
                    if action is not None:
                        cmd, req_id, thread_id = action
                        if cmd == "q":
                            stop_ev.set()
                            quit_pid = peer_pid
                            break
                        if cmd == "d" and try_detach_terminal(peer_pid):
                            synth = synthetic_turn_done_frames(req_id, thread_id)
                            with cs_lock:
                                cs.sendall(synth)
                            continue
                    us.sendall(raw)

                if quit_pid is not None:
                    break
                data = cs.recv(65536)
                if not data:
                    break
                rem.extend(data)

            if quit_pid is None:
                try:
                    us.shutdown(socket.SHUT_WR)
                except OSError:
                    pass
                t_s2c.join(timeout=1.0)
        except OSError:
            pass
        finally:
            if us is not None:
                try:
                    us.close()
                except OSError:
                    pass
            # Run terminal close before closing cs or releasing _active so the TUI never flickers
            # a disconnect message before detach/SIGTERM, and a draining proxy finishes cleanup.
            if quit_pid is not None:
                try:
                    close_tui_and_terminal(quit_pid)
                except Exception:
                    pass
            try:
                cs.close()
            except OSError:
                pass
            with self._active_lock:
                self._active -= 1
                if self._active == 0:
                    self._active_zero.notify_all()

    def _unlink_own_socket(self) -> None:
        if self.sock_ino is None:
            return
        try:
            if os.lstat(self.sock_path).st_ino == self.sock_ino:
                os.unlink(self.sock_path)
        except OSError:
            pass

    def _cleanup_own_state(self) -> None:
        st = read_state(self.state_path)
        if st.get("pid") == str(os.getpid()):
            try:
                os.unlink(self.state_path)
            except OSError:
                pass

    def _on_signal(self, signum: int, _frame: Any) -> None:
        self.stop_mode = "drain" if signum == signal.SIGUSR1 else "now"
        self._unlink_own_socket()
        if self.srv is not None:
            try:
                self.srv.close()
            except OSError:
                pass

    def serve(self) -> int:
        signal.signal(signal.SIGPIPE, signal.SIG_IGN)
        signal.signal(signal.SIGUSR1, self._on_signal)
        signal.signal(signal.SIGTERM, self._on_signal)
        signal.signal(signal.SIGINT, self._on_signal)

        ensure_private_dir(self.sock_dir)
        os.umask(0o077)
        try:
            os.unlink(self.sock_path)
        except FileNotFoundError:
            pass

        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(str(self.sock_path))
        os.chmod(self.sock_path, 0o600)
        srv.listen(64)
        self.srv = srv
        self.sock_ino = os.lstat(self.sock_path).st_ino
        write_state(self.state_path, os.getpid(), self.sock_path, self.ver)

        try:
            while self.stop_mode is None:
                try:
                    cs, _ = srv.accept()
                except OSError:
                    if self.stop_mode is not None:
                        break
                    continue
                threading.Thread(target=self._handle_client, args=(cs,), daemon=True).start()
        finally:
            self._unlink_own_socket()
            self._cleanup_own_state()
            try:
                srv.close()
            except OSError:
                pass
            if self.stop_mode == "drain":
                # Zero-downtime upgrade: keep relaying existing TUIs until all close.
                with self._active_lock:
                    while self._active > 0:
                        self._active_zero.wait(timeout=1.0)
        return 0


# --- CLI actions (--ensure, --stop) ------------------------------------------

def ensure_running(codex_home: Path, codex_bin: str | None) -> int:
    sock_dir, sock_path, lock_path, state_path, _ = runtime_paths(codex_home)
    ensure_private_dir(sock_dir)
    want_ver = script_version()

    with open(lock_path, "a+") as lf:
        fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
        st = read_state(state_path)
        try:
            old_pid = int(st.get("pid", "0"))
        except ValueError:
            old_pid = 0
        if (
            old_pid
            and st.get("ver") == want_ver
            and st.get("sock") == str(sock_path)
            and is_our_proxy_pid(old_pid)
            and can_connect(sock_path)
        ):
            # Refresh state mtime if script mtime advanced without content change.
            try:
                os.utime(state_path, None)
            except OSError:
                pass
            print(sock_path)
            return 0

        # Zero-downtime handoff if an older proxy version is running.
        if old_pid and is_our_proxy_pid(old_pid):
            try:
                os.kill(old_pid, signal.SIGUSR1)
            except OSError:
                pass
            deadline = time.monotonic() + 1.0
            while time.monotonic() < deadline and sock_path.exists():
                time.sleep(0.01)

        try:
            os.unlink(sock_path)
        except FileNotFoundError:
            pass

        cmd = [sys.executable, str(Path(__file__).resolve()), "--serve", "--codex-home", str(codex_home)]
        if codex_bin:
            cmd += ["--codex-bin", codex_bin]
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
            close_fds=True,
        )
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                return 1
            if read_state(state_path).get("pid") == str(proc.pid) and can_connect(sock_path):
                print(sock_path)
                return 0
            time.sleep(0.01)
    return 1


def stop_running(codex_home: Path) -> int:
    _, _, _, state_path, _ = runtime_paths(codex_home)
    st = read_state(state_path)
    try:
        pid = int(st.get("pid", "0"))
    except ValueError:
        pid = 0
    if pid and is_our_proxy_pid(pid):
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
    return 0


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(add_help=True)
    mode = ap.add_mutually_exclusive_group(required=True)
    mode.add_argument("--ensure", action="store_true")
    mode.add_argument("--serve", action="store_true")
    mode.add_argument("--stop", action="store_true")
    ap.add_argument("--codex-home", default=None)
    ap.add_argument("--codex-bin", default=None)
    args = ap.parse_args(argv)

    codex_home = Path(os.path.realpath(args.codex_home)) if args.codex_home else resolve_codex_home()
    if args.ensure:
        return ensure_running(codex_home, args.codex_bin)
    if args.stop:
        return stop_running(codex_home)
    return FastProxyServer(codex_home, args.codex_bin).serve()


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
