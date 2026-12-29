"""Run with python3 .../rex_integration.py [/path/to/chi]; uses temporary Git and fake Rex.

chi gets an environment of its own (no keys, a temporary HOME), and the faux model."""
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

HERE = Path(__file__).resolve().parent.parent
ORCHESTRATE = HERE / "extension/chi-orchestrate.ex"
REX = HERE.parent / "chi-rex/extension/chi-rex.ex"
ANSI = re.compile(rb"\x1b\[[0-?]*[ -/]*[@-~]")
FAKE = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
with open(os.environ['REX_RECORD'], 'a') as log: log.write(json.dumps(args) + '\\n')
if args[:2] == ['__internal','session-start']: print('<rex>fake pane context</rex>')
elif args[:1] == ['split']: print(json.dumps({'block_ids':['run-pane']}))
elif args[:1] == ['wait']: print(json.dumps({'exit_code':0}))
elif args[:1] == ['capture']: print('fixture pane output')
elif args[:2] == ['block','call']:
    method = args[-1]
    print(json.dumps({'size':{'columns':100},'process':{'last_exit':{'exit_code':0}},'program_status':{'records':[{'app':'chi','state':'idle'}]}}[method]))
elif args[:2] == ['window','new']: print(json.dumps({'window_id':'worker-tab','block_ids':['worker-pane']}))
elif args[:2] == ['window','ls']: print(json.dumps([{'window_id':'worker-tab'}]))
"""


def git(repo, *args):
    return subprocess.check_output(["git", "-C", repo, *args], text=True).strip()


def read_pty(fd, seconds, target=None):
    end = time.monotonic() + seconds
    data = b""
    while time.monotonic() < end:
        if select.select([fd], [], [], max(0, end - time.monotonic()))[0]:
            try:
                data += os.read(fd, 65536)
            except OSError:
                break
        if target and target in ANSI.sub(b"", data):
            break
    return ANSI.sub(b"", data)


def enter(fd, text, target=None, timeout=1):
    os.write(fd, text.encode() + b"\r")
    out = read_pty(fd, timeout, target)
    if target:
        assert target in out, out[-2500:].decode(errors="replace")
    return out


def wait_log(log, check, fd, timeout=7):
    end = time.monotonic() + timeout
    out = b""
    while time.monotonic() < end:
        if log.exists():
            for row in log.read_text().splitlines():
                args = json.loads(row)
                if check(args):
                    return args
        out += read_pty(fd, 0.1)
    raise AssertionError(f"expected Rex invocation missing: {out[-3500:]!r}; Rex log: {log.read_text() if log.exists() else ''}")


def script_tool(fd, tool, args):
    script = [{"content": [{"type": "toolCall", "id": "call-fixture", "name": tool, "arguments": args}], "stopReason": "toolUse"},
              {"content": [{"type": "text", "text": "faux run finished"}]}]
    enter(fd, "/fx-faux " + json.dumps(script), timeout=0.35)
    os.write(fd, b"Run the fixture tool\r")


def close_pty(pid, fd):
    os.close(fd)
    child, _ = os.waitpid(pid, os.WNOHANG)
    if not child:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        os.waitpid(pid, 0)


def worker_session(chi, argv, worktree, agent, env):
    pid, fd = pty.fork()
    if pid == 0:
        os.environ.clear()
        os.environ.update(env, REX_BLOCK="worker-pane")
        os.chdir(worktree)
        launch = argv[argv.index("--") + 2:]
        os.execv(chi, [chi, "--agent-dir", str(agent), "--offline", "--no-approve", "--no-extensions", "--provider", "faux", "--model", "faux-1", *launch])
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 45, 140, 0, 0))
    try:
        assert b"faux-1" in read_pty(fd, 4, b"faux-1")
        enter(fd, '/fx-faux [{"content":[{"type":"text","text":"Fixture worker reply"}]}]', timeout=0.25)
        out = read_pty(fd, 7, b"Fixture worker reply")
        assert b"Fixture worker reply" in out and b"Do the fixture task" in out, out[-1200:]
        sessions = Path(argv[argv.index("--session-dir") + 1])
        for _ in range(10):
            if any("Fixture worker reply" in path.read_text() for path in sessions.glob("*.jsonl")):
                break
            read_pty(fd, 0.1)
        else:
            raise AssertionError("worker did not persist its reply")
        enter(fd, "/quit", timeout=0.5)
    finally:
        close_pty(pid, fd)


def test(chi, root):
    repo = root / "project"
    repo.mkdir()
    git(repo, "init", "-q")
    git(repo, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-qm", "initial")
    agent = root / "agent"
    agent.mkdir()
    bin_dir = root / "bin"
    bin_dir.mkdir()
    rex = bin_dir / "rex"
    rex.write_text(FAKE)
    rex.chmod(0o755)
    log = root / "rex.log"
    home = root / "home"
    home.mkdir()
    env = dict(HOME=str(home), CHI_CODING_AGENT_DIR=str(agent), LANG="en_US.UTF-8", PATH=f"{bin_dir}:{os.environ['PATH']}", TERM="xterm-256color", REX_BLOCK="main-pane",
               REX_RECORD=str(log), CHI_TEST_FAUX="1", CHI_ORCHESTRATE_ROOT=str(root / "worktrees"))
    pid, fd = pty.fork()
    if pid == 0:
        os.environ.clear()
        os.environ.update(env)
        os.chdir(repo)
        os.execv(chi, [chi, "--agent-dir", str(agent), "--no-session", "--offline", "--no-approve", "--no-extensions",
                       "--provider", "faux", "--model", "faux-1", "-e", str(REX), "-e", str(ORCHESTRATE)])
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 45, 140, 0, 0))
    try:
        assert b"faux-1" in read_pty(fd, 4, b"faux-1")
        wait_log(log, lambda a: a[:2] == ["__internal", "session-start"] and "chi" in a, fd)
        enter(fd, "/rex-shell right", timeout=0.4)
        wait_log(log, lambda a: a[:1] == ["split"] and "--split=right" in a, fd)
        script_tool(fd, "run_in_pane", {"command": "echo fixture", "wait": False})
        wait_log(log, lambda a: a[:1] == ["capture"] and "run-pane" in a, fd)
        read_pty(fd, 0.5)
        enter(fd, "/orchestrate demo", b"Orchestrating demo", 5)
        tracker = repo / ".chi/orchestrations/demo.md"
        tracker.write_text(tracker.read_text().replace("_Not set yet._", "Exercise the integration").replace("## Tasks\n", "## Tasks\n\n- T1: Fixture\n"))
        script_tool(fd, "dispatch", {"task_id": "T1", "title": "Fixture", "brief": "Do the fixture task"})
        argv = wait_log(log, lambda a: a[:2] == ["window", "new"] and "--session-id" in a, fd)
        worktree = Path(argv[argv.index("-c") + 1])
        assert git(worktree, "branch", "--show-current") == "demo/t1-fixture"
        inbox = Path(str(worktree) + ".inbox.jsonl")
        assert "Do the fixture task" in inbox.read_text()
        assert "T1 | Fixture" in tracker.read_text()
        read_pty(fd, 0.5)
        enter(fd, '/fx-faux [{"content":[{"type":"text","text":"Coordinator received report"}]}]', timeout=0.3)
        worker_session(chi, argv, worktree, agent, env)
        reports = read_pty(fd, 7, b"Coordinator received report")
        assert b"Fixture worker reply" in reports and b"Coordinator received report" in reports, reports[-2000:]
        script_tool(fd, "message_worker", {"task_id": "T1", "message": "Follow up on the fixture"})
        wait_log(log, lambda a: a[:2] == ["window", "ls"], fd)
        assert "Follow up on the fixture" in inbox.read_text()
        read_pty(fd, 0.5)
        dirty = worktree / "uncommitted"
        dirty.write_text("keep me")
        script_tool(fd, "close_worker", {"task_id": "T1"})
        assert b"uncommitted changes" in read_pty(fd, 5, b"uncommitted changes")
        assert dirty.exists() and '["window", "close"' not in log.read_text()
        dirty.unlink()
        read_pty(fd, 0.4)
        script_tool(fd, "close_worker", {"task_id": "T1"})
        wait_log(log, lambda a: a[:2] == ["window", "close"], fd)
        read_pty(fd, 0.5)
        assert not worktree.exists()
        assert "demo/t1-fixture" in git(repo, "branch", "--list")
        enter(fd, "/orchestrate off", b"Orchestration off", 3)
        assert not Path(str(tracker) + ".lock").exists()
        enter(fd, "/quit", timeout=0.5)
    finally:
        close_pty(pid, fd)


if __name__ == "__main__":
    import shutil
    binary = sys.argv[1] if len(sys.argv) > 1 else shutil.which("chi")
    with tempfile.TemporaryDirectory() as tmp:
        test(binary, Path(tmp))
    print("Rex/Chi smoke passed: hook, split, runner, dispatch, messaging and close")
