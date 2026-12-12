"""CFG-1472 on the server (the user 2026-12-12: "after a session no longer exists for a chat tab, it should be removed, unless it
has running background processes. clicking x should then ask if the background processes should be killed or if the user just
wants to hide the tab or cancel"): aos/jobs.py stops a tmux-launch job PROPERLY — TERM (+ CONT) to its pane's process group, which
the pane shell forwards to the job (tmux-launch.sh exit_file_prelude), so the pane still writes the log's EXIT_CODE line; a job
that ignores TERM is killed after the wait, its session with it — and POST /api/session/<p>/jobs {"op": "kill"} does that for every
running job of the project. The processes here are this test's own children in their own process groups; tmux is a fake."""
import json
import os
import signal
import stat
import subprocess
import threading
import time
import urllib.error
import urllib.request

import pytest

import server
from aos import jobs
from test_background_server import FS_STUB, _get


class FakeTmux:
    """What `tmux list-panes -s -t=<name>:` and `kill-session` answer: pane pids per session name."""

    def __init__(self, panes):
        self.panes, self.calls = panes, []

    def __call__(self, argv, **kw):
        self.calls.append(argv)
        name = next((a[1:].rstrip(":") for a in argv if a.startswith("=")), "")
        if argv[1] == "list-panes":
            pids = self.panes.get(name)
            return subprocess.CompletedProcess(argv, 0 if pids else 1, "\n".join(str(p) for p in pids or []) + "\n", "" if pids else "can't find session")
        if argv[1] == "kill-session":
            self.panes.pop(name, None)
            return subprocess.CompletedProcess(argv, 0, "", "")
        return subprocess.CompletedProcess(argv, 1, "", "unknown")


def _job(script):
    """A 'pane shell' of its own process group, like tmux's."""
    return subprocess.Popen(["bash", "-c", script], start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def test_pane_pids_asks_for_the_exact_session_and_reads_only_numbers():
    t = FakeTmux({"voice": [4242, 4243]})
    assert jobs.pane_pids("voice", run=t) == [4242, 4243]
    assert t.calls[-1][:5] == ["tmux", "list-panes", "-s", "-t", "=voice:"], "exact: a plain -t prefix-matches a sibling (CFG-616)"
    assert jobs.pane_pids("nope", run=t) == []

    def boom(argv, **kw):
        raise OSError("no tmux")
    assert jobs.pane_pids("voice", run=boom) == []


def test_a_job_that_takes_term_ends_on_term_and_its_pane_is_left_to_write_its_exit_line():
    p = _job("sleep 60")
    t = FakeTmux({"voice": [p.pid]})
    r = jobs.stop("voice", run=t, wait=5)
    p.wait(timeout=5)
    assert r["ok"] is True and r["how"] == "term" and r["job"] == "voice", r
    assert p.returncode == -signal.SIGTERM, p.returncode
    assert not any(c[1] == "kill-session" for c in t.calls), "the pane ends the session itself once the job is gone"


def test_a_job_that_ignores_term_is_killed_after_the_wait_and_its_session_with_it():
    p = _job('trap "" TERM; sleep 60')   # bash and its sleep both ignore TERM (the disposition survives the exec)
    time.sleep(0.3)   # the trap is set
    t = FakeTmux({"stubborn": [p.pid]})
    t0 = time.monotonic()
    r = jobs.stop("stubborn", run=t, wait=0.6)
    p.wait(timeout=5)
    print("stop:", r, "after", round(time.monotonic() - t0, 2), "s")
    assert r["ok"] is True and r["how"] == "kill", r
    assert p.returncode == -signal.SIGKILL, p.returncode
    assert any(c[1] == "kill-session" and c[-1] == "=stubborn" for c in t.calls), t.calls
    assert time.monotonic() - t0 < 5


def test_a_session_already_gone_is_ok_and_nothing_is_signalled():
    sent = []
    r = jobs.stop("gone", run=FakeTmux({}), kill=lambda pid, sig: sent.append((pid, sig)))
    assert r == {"job": "gone", "ok": True, "how": "gone", "detail": "its tmux session is already gone"} and sent == []


def test_alive_treats_a_zombie_as_gone():
    p = _job("true")
    time.sleep(0.3)   # exited, not yet reaped: a zombie
    assert jobs.alive(p.pid) is False
    p.wait()
    assert jobs.alive(os.getpid()) is True and jobs.alive(2 ** 22 - 1) is False


# ---- the server: POST /api/session/<p>/jobs {"op": "kill"} ----------------------------------------------------------------
@pytest.fixture
def srv(tmp_path, monkeypatch):
    """A shell with stub sessions (alpha live and idle), GPI jobs (voice runs for alpha; svc is a service of the config project, no
    job) and a tmux table — test_background_server's desk, with the app in hand."""
    for k in ("GPI_STATE", "AFD_URL", "AFD_TOKEN", "CONTEXT_BUDGET_DIR", "LOOP_STATE_DIR", "CARE_FILE", "CARE_AFK_FILE", "LOOP_STATUS_FILE"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = tmp_path / "fs.sh"
    fs.write_text(FS_STUB)
    fs.chmod(fs.stat().st_mode | stat.S_IEXEC)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: busy, pid 11, context 40 %\nalpha: idle, pid 21, context 20 %\n")
    fleet = tmp_path / "fleet"
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n"
        "| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n| alpha | P1 | — | `~/alpha` | x | w | code | active | n |\n")
    for d in ("c", "alpha"):
        (tmp_path / d).mkdir()
    now = int(time.time())
    (tmp_path / ".claude").mkdir()
    (tmp_path / ".claude" / ".gpi-state.json").write_text(json.dumps({"ops": {
        "svc": {"label": "aos-shell prototype :8431", "kind": "service", "tmux_session": "svc", "started": now - 99},
        "voice": {"label": "Voice batch alpha", "pct": 5, "detail": "IndexTTS-2", "tmux_session": "voice", "started": now - 50}}}))
    table = {"svc": {"project": "cfg-agent-fleet", "path": str(tmp_path / "c")}, "voice": {"project": "alpha", "path": str(tmp_path / "alpha")}}
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "session_record", lambda pid: {"status": "idle", "sessionId": "s"}, raising=False)
    monkeypatch.setattr(app, "transcript_for", lambda pid: None)
    monkeypatch.setattr(app, "tmux_live", lambda: set(table))
    monkeypatch.setattr(app, "tmux_projects", lambda: table)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "app": app}
    httpd.shutdown()


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def test_kill_stops_every_running_job_of_the_project_and_names_each(srv, monkeypatch):
    app, base = srv["app"], srv["base"]
    stopped = []
    monkeypatch.setattr(app, "job_stop", lambda name: stopped.append(name) or {"job": name, "ok": True, "how": "term", "detail": "ended"})
    fs = _get(base + "/api/fleet-state")
    assert [j["key"].split("@")[0] for j in fs["background"]["alpha"]["jobs"] if j["state"] == "running"] == ["voice"], fs["background"]["alpha"]
    code, r = _post(base + "/api/session/alpha/jobs", {"op": "kill"})
    assert (code, r) == (200, {"ok": True, "stopped": [{"job": "voice", "ok": True, "how": "term", "detail": "ended"}]}), (code, r)
    assert stopped == ["voice"]
    # a project with no running job (a service is not a job, CFG-1100): nothing to stop, nothing signalled
    code, r = _post(base + "/api/session/cfg-agent-fleet/jobs", {"op": "kill"})
    assert (code, r) == (200, {"ok": True, "stopped": []}) and stopped == ["voice"], (code, r)
    code, r = _post(base + "/api/session/alpha/jobs", {"op": "hide"})
    assert code == 400 and r["ok"] is False, (code, r)


def test_a_test_copy_never_kills_a_job(srv, monkeypatch):
    app, base = srv["app"], srv["base"]
    stopped = []
    monkeypatch.setattr(app, "job_stop", lambda name: stopped.append(name) or {"job": name, "ok": True, "how": "term", "detail": ""})
    app.cfg.host_actions = False
    try:
        code, r = _post(base + "/api/session/alpha/jobs", {"op": "kill"})
    finally:
        app.cfg.host_actions = True
    assert code == 200 and r["ok"] is False and "test copy" in r["error"] and stopped == [], (code, r)
