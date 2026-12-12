"""The DEV 2026-12-03, after a test instance opened Audacity on the user's desktop: "just make sure in the future i am warned
before sth like this happens". Every aos-shell instance other than the live one (8431) warns the user before it starts,
because a test instance is a real server that can open programs and files on the user's Windows desktop."""
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

import pytest

SERVE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "tools", "serve.sh")
TMUX_LAUNCH = os.path.join(os.path.dirname(SERVE), "..", "..", "..", "setup", "scripts", "tmux-launch.sh")


def warn(port, tmp_path):
    log = tmp_path / "notified"
    env = dict(os.environ, AOS_NOTIFY=f"cat >> {log}")
    r = subprocess.run(["bash", SERVE, "warn", str(port)], capture_output=True, text=True, env=env, timeout=20)
    return r, (log.read_text() if log.exists() else "")


def test_a_test_instance_warns_before_it_starts(tmp_path):
    r, sent = warn(8437, tmp_path)
    assert r.returncode == 0
    assert "8437" in sent and "open programs" in sent
    assert "8437" in r.stdout and "open programs" in r.stdout


def test_the_live_instance_does_not_warn(tmp_path):
    r, sent = warn(8431, tmp_path)
    assert r.returncode == 0 and sent == "" and r.stdout == ""


# the DEV 2026-12-05: "afos calendar shows: ModuleNotFoundError: No module named 'icalendar'" — a restart from a shell whose PATH put
# miniconda 3.13 first started the live 8431 on an interpreter without the user-site packages (icalendar, faster-whisper,
# gender-guesser live under /usr/bin/python3 = 3.12). The server's interpreter must not depend on the launching shell's PATH.
def interpreter(tmp_path, **env_over):
    fake = tmp_path / "bin"
    fake.mkdir(exist_ok=True)
    (fake / "python3").write_text("#!/bin/sh\necho fake\n")
    (fake / "python3").chmod(0o755)
    env = dict(os.environ, PATH=f"{fake}:{os.environ['PATH']}")
    env.pop("AOS_PYTHON", None)
    env.update(env_over)
    r = subprocess.run(["bash", SERVE, "python"], capture_output=True, text=True, env=env, timeout=20)
    return r


def test_the_server_python_ignores_a_python3_first_on_path(tmp_path):
    r = interpreter(tmp_path)
    assert r.returncode == 0, r.stderr
    print("serve.sh python →", r.stdout.strip())
    assert r.stdout.strip() == "/usr/bin/python3"


def test_aos_python_overrides_the_interpreter(tmp_path):
    r = interpreter(tmp_path, AOS_PYTHON="/opt/other/python3")
    assert r.returncode == 0 and r.stdout.strip() == "/opt/other/python3"


# `afos stop` must stop the server. The template's E2E (`e2e-podman.sh --test afos`) failed "afos stop stops it" from the
# CFG-1437 exit file until CFG-1463: tmux-launch.sh's pane trapped the hang-up to write <log>.exit at the job's true end,
# so `tmux kill-session` no longer ended the job (the kernel hangs up the job's process group only when the pane shell
# exits). The container has no user systemd, hence no scope for stop to end, and the server ran on. stop now ends the
# server itself, whatever tmux does. These start a throwaway server (a stand-in server.py on a free port) through the
# real serve.sh and tmux-launch.sh, on a private tmux server.
FAKE_SERVER = """import http.server, signal, sys
port = int(sys.argv[sys.argv.index("--port") + 1])
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
http.server.ThreadingHTTPServer(("127.0.0.1", port), http.server.BaseHTTPRequestHandler).serve_forever()
"""
TAKEN = {8422, 8431, 8432, 8436, 8437, 8440}   # live and test instances on the owner's machine: never these


def free_port():
    while True:
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        if port not in TAKEN:
            return port


def answers(port):
    try:
        socket.create_connection(("127.0.0.1", port), timeout=1).close()
        return True
    except OSError:
        return False


def user_scope_works():
    try:
        r = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=1G", "--", "true"],
                           capture_output=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return False
    ctl = f"/sys/fs/cgroup/user.slice/user-{os.getuid()}.slice/user@{os.getuid()}.service/cgroup.controllers"
    delegated = not os.path.exists(ctl) or "memory" in open(ctl).read().split()
    return r.returncode == 0 and delegated


class Throwaway:
    """serve.sh and tmux-launch.sh copied into a temp tree with a stand-in server.py; a private tmux server; gpi mocked."""

    def __init__(self, scope):
        self.port = free_port()
        self.root = tempfile.mkdtemp(prefix="aoss-", dir="/tmp")   # short: a tmux socket path is limited to ~108 bytes
        shell = os.path.join(self.root, "prototypes", "aos-shell")
        os.makedirs(os.path.join(shell, "tools"))
        os.makedirs(os.path.join(self.root, "setup", "scripts"))
        os.makedirs(os.path.join(self.root, "bin"))
        shutil.copy(SERVE, os.path.join(shell, "tools", "serve.sh"))
        shutil.copy(TMUX_LAUNCH, os.path.join(self.root, "setup", "scripts", "tmux-launch.sh"))
        with open(os.path.join(shell, "server.py"), "w") as f:
            f.write(FAKE_SERVER)
        gpi = os.path.join(self.root, "bin", "gpi")
        with open(gpi, "w") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(gpi, 0o755)
        self.serve_sh = os.path.join(shell, "tools", "serve.sh")
        self.shell = shell
        self.env = {k: v for k, v in os.environ.items() if k != "TMUX"}
        self.env.update(PATH=os.path.join(self.root, "bin") + ":" + os.environ["PATH"], TMUX_TMPDIR=self.root,
                        TMUX_LAUNCH_JOBS_DIR=os.path.join(self.root, "jobs"), CONFIG_REPO=os.path.join(self.root, "none"),
                        AOS_NOTIFY="cat >/dev/null", AOS_PYTHON=sys.executable)
        if not scope:   # what the E2E container has: no working `systemd-run --user`, so the job runs outside a scope
            self.env["TMUX_LAUNCH_SYSTEMD_RUN"] = "/bin/false"

    def run(self, *args, timeout=60):
        return subprocess.run(["bash", *args], capture_output=True, text=True, env=self.env, timeout=timeout)

    def serve(self, cmd):
        return self.run(self.serve_sh, cmd, str(self.port))

    def tmux(self, *args):
        return subprocess.run(["tmux", *args], capture_output=True, text=True, env=self.env, timeout=20)

    def server_pids(self):
        """This tree's server processes: the interpreter running server.py from this tree's aos-shell directory."""
        found = []
        for pid in filter(str.isdigit, os.listdir("/proc")):
            try:
                argv = open(f"/proc/{pid}/cmdline", "rb").read().split(b"\0")
                cwd = os.readlink(f"/proc/{pid}/cwd")
            except OSError:
                continue
            if b"server.py" in argv[1:2] and cwd == self.shell:
                found.append(int(pid))
        return found

    def gone_within(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            if not answers(self.port) and not self.server_pids():
                return True
            time.sleep(0.2)
        return False

    def close(self):
        for pid in self.server_pids():
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
        self.tmux("kill-server")
        for suffix in ("", ".meta", ".exit", ".exit.tmp"):
            try:
                os.remove(f"/tmp/aos-shell-{self.port}.log{suffix}")
            except OSError:
                pass
        shutil.rmtree(self.root, ignore_errors=True)


@pytest.fixture
def throwaway():
    made = []

    def make(scope=False):
        t = Throwaway(scope)
        made.append(t)
        return t

    yield make
    for t in made:
        t.close()


def started(t):
    r = t.serve("start")
    assert r.returncode == 0 and t.server_pids(), f"the throwaway did not come up: {r.stdout}{r.stderr}"
    return t.server_pids()


def test_stop_ends_a_server_outside_a_scope(throwaway):
    t = throwaway(scope=False)
    started(t)
    r = t.serve("stop")
    gone = t.gone_within(10)
    print(f"serve.sh stop {t.port} (no scope): rc {r.returncode}, out {r.stdout.strip()!r} {r.stderr.strip()!r}; "
          f"answers after: {answers(t.port)}, server pids after: {t.server_pids()}")
    assert gone, "the server still runs after stop"
    assert r.returncode == 0 and r.stdout.strip() == f"stopped {t.port}"


def test_restart_replaces_a_server_outside_a_scope(throwaway):
    t = throwaway(scope=False)
    before = started(t)
    r = t.serve("restart")
    after = t.server_pids()
    print(f"serve.sh restart {t.port} (no scope): rc {r.returncode}; server pids before {before}, after {after}")
    assert r.returncode == 0, r.stdout + r.stderr
    assert after and not set(before) & set(after), "the old server still runs: the restart replaced nothing"
    assert answers(t.port)


def test_stop_spares_the_tmux_server_and_its_other_sessions(throwaway):
    # The launch starts the private tmux server here, so the tmux server's own command line holds "server.py --port N"
    # (it is the first client's) — stop must neither kill it nor read it as the server still running.
    t = throwaway(scope=False)
    started(t)
    assert t.tmux("new-session", "-d", "-s", "bystander", "sleep 300").returncode == 0
    r = t.serve("stop")
    alive = t.tmux("has-session", "-t=bystander").returncode == 0
    print(f"serve.sh stop {t.port}: rc {r.returncode}, out {r.stdout.strip()!r} {r.stderr.strip()!r}; bystander alive: {alive}")
    assert alive, "stop took another tmux session with it"
    assert t.gone_within(10)
    assert r.returncode == 0 and r.stdout.strip() == f"stopped {t.port}"


@pytest.mark.skipif(not shutil.which("systemd-run") or not user_scope_works(), reason="no working systemd-run --user scope")
def test_stop_ends_a_server_in_its_scope(throwaway):
    # the owner's machine: tmux-launch puts the job in a memory-capped user scope, and stop ends the scope
    t = throwaway(scope=True)
    before = started(t)
    r = t.serve("restart")
    after = t.server_pids()
    print(f"serve.sh restart {t.port} (scope): rc {r.returncode}; server pids before {before}, after {after}")
    assert r.returncode == 0 and after and not set(before) & set(after), r.stdout + r.stderr
    r = t.serve("stop")
    gone = t.gone_within(10)
    print(f"serve.sh stop {t.port} (scope): rc {r.returncode}, out {r.stdout.strip()!r}; answers after: {answers(t.port)}")
    assert gone
    assert r.returncode == 0 and r.stdout.strip() == f"stopped {t.port}"
