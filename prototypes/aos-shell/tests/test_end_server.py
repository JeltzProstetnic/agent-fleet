"""CFG-1451 on the server: POST /api/session/<p>/end {"op": "end"} runs the session's own `end` through fleet-session.sh stop
(remote-session.sh end-exit — the typing gate gets the click as --ordered) off the request thread; {"op": "interrupt"} runs
fleet-session.sh interrupt; GET /api/fleet-state says which live session is shutting down (`sessions[p].ending`: by AFOS's job,
a live remote-session driver, or the user's own `end` armed as a watcher) and how AFOS's own jobs went (`ending[p]`: running,
interrupting, done, failed, interrupted — kept a while after they finish, so a reloaded page still learns the outcome).

Nothing here reaches a real session: the stub fleet-session.sh logs its calls and blocks its `stop` until a go-file appears,
the follow dir is a temp dir, the "driver" of a marker is this test process."""
import json
import os
import threading
import time
import urllib.error
import urllib.request

import pytest

import server
from aos import ending
from test_night_server import _exe, calls

FS_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "the old reply" ;;
  stop) for i in $(seq 1 600); do [ -f "$STUB/stop.go" ] && break; sleep 0.05; done
        [ -f "$STUB/stop.err" ] && cat "$STUB/stop.err" >&2
        rc=0; [ -f "$STUB/stop.rc" ] && rc=$(cat "$STUB/stop.rc")
        [ "$rc" = 0 ] && echo "stopped $2: pid 21 gone"
        exit "$rc" ;;
  interrupt) [ -f "$STUB/interrupt.err" ] && cat "$STUB/interrupt.err" >&2
        rc=0; [ -f "$STUB/interrupt.rc" ] && rc=$(cat "$STUB/interrupt.rc")
        [ "$rc" = 0 ] && { echo "remote-session: interrupt done: pid 21 stays; told it the shutdown was interrupted (submitted)" >&2
                           echo "interrupted $2's shutdown: pid 21 stays; told it the shutdown was interrupted (submitted)"; }
        exit "$rc" ;;
  *) exit 2 ;;
esac
"""
LIST = "cfg-agent-fleet: idle, pid 11, context 40 %\nalpha: busy, pid 21, context 55 %\n"


@pytest.fixture
def end(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    follow = tmp_path / "follow"
    follow.mkdir()
    monkeypatch.setenv("SHUTDOWN_FOLLOW_DIR", str(follow))
    fs = _exe(tmp_path / "fs.sh", FS_STUB)
    (tmp_path / "list.txt").write_text(LIST)
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Anna Muster\n\n**Anna Muster** — tester\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| alpha | P1 | — | `~/alpha` | x | w | code | active | n |\n| beta | P2 | — | `~/beta` | x | w | code | active | n |\n")
    for d in ("c", "alpha", "beta"):
        (tmp_path / d).mkdir()
    records = {11: {"status": "idle", "sessionId": "s-coord"}, 21: {"status": "busy", "sessionId": "s-alpha"}}
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "session_record", lambda pid: records.get(pid), raising=False)
    monkeypatch.setattr(app, "transcript_for", lambda pid: None)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "app": app, "follow": follow}
    (tmp_path / "stop.go").touch()   # a stop still blocking in its thread ends
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def _until(pred, seconds=8):
    end = time.time() + seconds
    while time.time() < end:
        v = pred()
        if v:
            return v
        time.sleep(0.05)
    return pred()


def _fs(end):
    end["app"]._cache.pop("sessions", None)
    return _get(end["base"] + "/api/fleet-state")


# ---- end: the click → fleet-session stop with the words, off the request thread; the state while it runs and after ----
def test_end_runs_the_sessions_own_end_through_fleet_session_stop(end):
    code, r = _post(end["base"] + "/api/session/alpha/end", {"op": "end"})
    assert code == 200 and r["ok"], r
    got = _until(lambda: calls(end["tmp"], "stop"))
    assert got == [["stop", "alpha", "--ordered", ending.words("end", "alpha")]], got
    fs = _fs(end)
    assert fs["sessions"]["alpha"]["ending"]["by"] == "aos-shell", fs["sessions"]["alpha"]
    assert fs["sessions"]["cfg-agent-fleet"]["ending"] is None
    assert fs["ending"]["alpha"]["state"] == "running", fs["ending"]
    code, r = _post(end["base"] + "/api/session/alpha/end", {"op": "end"})
    assert code == 409 and not r["ok"] and "already shutting down" in r["error"], (code, r)
    assert len(calls(end["tmp"], "stop")) == 1, "no second stop"
    (end["tmp"] / "stop.go").touch()
    v = _until(lambda: (lambda e: e and e.get("state") == "done" and e)(_fs(end)["ending"].get("alpha")))
    assert v and v["state"] == "done" and v["at"], v
    assert _fs(end)["sessions"]["alpha"]["ending"] is None, "the job is over: nothing ends it any more (the list still names it until its next poll)"


def test_a_refused_stop_reads_failed_with_the_drivers_reason(end):
    (end["tmp"] / "stop.rc").write_text("3")
    (end["tmp"] / "stop.err").write_text("fleet-session: pid 21 has no transcript — cannot tell when its shutdown ends; nothing typed\n")
    (end["tmp"] / "stop.go").touch()
    code, r = _post(end["base"] + "/api/session/alpha/end", {"op": "end"})
    assert code == 200 and r["ok"]
    v = _until(lambda: (lambda e: e and e.get("state") == "failed" and e)(_fs(end)["ending"].get("alpha")))
    assert v and "no transcript" in v["detail"], v
    assert _fs(end)["sessions"]["alpha"]["ending"] is None
    code, r = _post(end["base"] + "/api/session/alpha/end", {"op": "end"})   # a failed job does not block the next click
    assert code == 200 and r["ok"]
    assert _until(lambda: len(calls(end["tmp"], "stop")) == 2), calls(end["tmp"], "stop")


def test_end_refuses_a_session_that_is_not_running_and_an_unknown_op(end):
    code, r = _post(end["base"] + "/api/session/beta/end", {"op": "end"})
    assert code == 409 and not r["ok"] and "not running" in r["error"], (code, r)
    code, r = _post(end["base"] + "/api/session/alpha/end", {"op": "kill"})
    assert code == 400 and not r["ok"]
    assert calls(end["tmp"], "stop") == [] and calls(end["tmp"], "interrupt") == []


# ---- interrupt: the × clicked again while it blinks ----
def test_interrupt_runs_fleet_session_interrupt_and_the_end_reads_interrupted(end):
    _post(end["base"] + "/api/session/alpha/end", {"op": "end"})
    _until(lambda: calls(end["tmp"], "stop"))
    code, r = _post(end["base"] + "/api/session/alpha/end", {"op": "interrupt"})
    assert code == 200 and r["ok"], r
    got = _until(lambda: calls(end["tmp"], "interrupt"))
    assert got == [["interrupt", "alpha", "--ordered", ending.words("interrupt", "alpha")]], got
    v = _until(lambda: (lambda e: e and e["state"] in ("interrupting", "interrupted") and e)(_fs(end)["ending"].get("alpha")))
    assert v["state"] == "interrupting", "the stop driver has not returned yet"
    (end["tmp"] / "stop.rc").write_text("4")   # the driver was ended under fleet-session's feet
    (end["tmp"] / "stop.err").write_text("fleet-session: remote-session exited 143 with no message\n")
    (end["tmp"] / "stop.go").touch()
    v = _until(lambda: (lambda e: e and e["state"] == "interrupted" and e)(_fs(end)["ending"].get("alpha")))
    assert v and "stays" in v["detail"] and v["interrupt"]["state"] == "ok", v
    assert _fs(end)["sessions"]["alpha"]["ending"] is None


def test_interrupt_of_the_users_own_end_armed_as_a_watcher(end):
    (end["follow"] / "21").write_text(f"tok\nend\n/x/t.jsonl\n0\ns-alpha\n{int(time.time())}\n")
    fs = _fs(end)
    assert fs["sessions"]["alpha"]["ending"] == {"by": "console", "since": fs["sessions"]["alpha"]["ending"]["since"], "words": "end", "restart": False}, fs["sessions"]["alpha"]
    code, r = _post(end["base"] + "/api/session/alpha/end", {"op": "interrupt"})
    assert code == 200 and r["ok"], r
    got = _until(lambda: calls(end["tmp"], "interrupt"))
    assert got and got[0][:2] == ["interrupt", "alpha"]
    v = _until(lambda: (lambda e: e and e["state"] == "interrupted" and e)(_fs(end)["ending"].get("alpha")))
    assert v and v["state"] == "interrupted", v
    assert calls(end["tmp"], "stop") == [], "no end of AFOS's own was involved"


def test_a_live_driver_marker_reads_as_ending_by_a_driver(end):
    (end["follow"] / "driver.21").write_text(f"{os.getpid()}\n{ending.proc_start(os.getpid())}\nend-exit\n{int(time.time())}\n")
    e = _fs(end)["sessions"]["alpha"]["ending"]
    assert e and e["by"] == "driver" and e["action"] == "end-exit", e
    code, r = _post(end["base"] + "/api/session/alpha/end", {"op": "end"})
    assert code == 409 and "already shutting down" in r["error"], "a driver's shutdown is a shutdown: no second end"


# ---- CFG-1477: a clear-and-restart is no end (the user 2026-12-12: "the x blinking red and \"this session is shutting down\" is
# wrong for a session that is clearing and restarting, should be yellow loop circle blinking, \"this session is restarting for
# fresh context\" and the x stays gray") ----
def test_a_care_cls_restart_driver_reads_as_a_restart_and_an_end_meanwhile_is_refused_in_those_words(end):
    (end["follow"] / "driver.21").write_text(f"{os.getpid()}\n{ending.proc_start(os.getpid())}\ncls-restart\n{int(time.time())}\n")
    e = _fs(end)["sessions"]["alpha"]["ending"]
    print(e)
    assert e and e["by"] == "driver" and e["action"] == "cls-restart" and e["restart"] is True, e
    code, r = _post(end["base"] + "/api/session/alpha/end", {"op": "end"})
    print(code, r)
    assert code == 409 and "restarting for fresh context" in r["error"] and "shutting down" not in r["error"], (code, r)
    assert calls(end["tmp"], "stop") == [], "nothing typed beside the caretaker's driver"


def test_a_cls_under_its_own_loop_restarts_and_keeps_restarting_through_its_clear_until_startup_is_in(end, monkeypatch):
    loops = end["tmp"] / "loops"
    loops.mkdir()
    monkeypatch.setenv("LOOP_STATE_DIR", str(loops))
    (loops / "21").write_text("state=active\npid=21\nproject=alpha\n")
    (end["follow"] / "21").write_text(f"tok\ncls\n/x/t.jsonl\n0\ns-alpha\n{int(time.time())}\n")
    e = _fs(end)["sessions"]["alpha"]["ending"]
    print("cls under its loop:", e)
    assert e["by"] == "console" and e["words"] == "cls" and e["restart"] is True, e
    (loops / "21").write_text("state=ended\npid=21\nproject=alpha\n")   # whatever else changes after the /clear …
    monkeypatch.setattr(end["app"], "session_record", lambda pid: {"status": "idle", "sessionId": "s-alpha-2"} if pid == 21 else None)
    e = _fs(end)["sessions"]["alpha"]["ending"]
    print("after /clear:", e)
    assert e["restart"] is True, "… the record outlived the /clear: the watcher is submitting startup"
    os.remove(end["follow"] / "21")   # startup is in: the watcher removed its record
    assert _fs(end)["sessions"]["alpha"]["ending"] is None, "the new session works: back to normal"


def test_a_plain_cls_with_nothing_after_it_reads_as_an_end(end):
    (end["follow"] / "21").write_text(f"tok\ncls\n/x/t.jsonl\n0\ns-alpha\n{int(time.time())}\n")
    e = _fs(end)["sessions"]["alpha"]["ending"]
    assert e["by"] == "console" and e["restart"] is False, e
    code, r = _post(end["base"] + "/api/session/alpha/end", {"op": "end"})
    assert code == 409 and "already shutting down" in r["error"], (code, r)


def test_interrupt_with_nothing_running_is_refused_and_a_failed_interrupt_says_why(end):
    code, r = _post(end["base"] + "/api/session/alpha/end", {"op": "interrupt"})
    assert code == 409 and not r["ok"] and "no shutdown" in r["error"], (code, r)
    assert calls(end["tmp"], "interrupt") == []
    _post(end["base"] + "/api/session/alpha/end", {"op": "end"})
    _until(lambda: calls(end["tmp"], "stop"))
    (end["tmp"] / "interrupt.rc").write_text("3")
    (end["tmp"] / "interrupt.err").write_text("fleet-session: pid 21 shows a dialog (record status waiting) — an Esc there would answer the dialog, not stop the turn; answer it in its console first — nothing touched\n")
    code, r = _post(end["base"] + "/api/session/alpha/end", {"op": "interrupt"})
    assert code == 200 and r["ok"]
    v = _until(lambda: (lambda e: e and e.get("interrupt") and e["interrupt"]["state"] == "failed" and e)(_fs(end)["ending"].get("alpha")))
    assert v and v["state"] == "running" and "dialog" in v["interrupt"]["detail"], v
    assert _fs(end)["sessions"]["alpha"]["ending"]["by"] == "aos-shell", "the shutdown goes on"


def test_a_test_copy_refuses_end_and_interrupt(end):
    end["app"].cfg.host_actions = False
    for op in ("end", "interrupt"):
        code, r = _post(end["base"] + "/api/session/alpha/end", {"op": op})
        assert r["ok"] is False and "test copy" in r["error"], (op, r)
    assert calls(end["tmp"], "stop") == [] and calls(end["tmp"], "interrupt") == []


def test_a_finished_job_is_kept_a_while_then_dropped(end, monkeypatch):
    monkeypatch.setattr(ending, "KEEP", 2.0)   # a fleet-state read takes a fraction of a second: long enough to be seen, short enough to wait out
    (end["tmp"] / "stop.go").touch()
    _post(end["base"] + "/api/session/alpha/end", {"op": "end"})
    v = _until(lambda: (lambda e: e and e["state"] == "done" and e)(_fs(end)["ending"].get("alpha")))
    assert v and v["state"] == "done", v
    assert _until(lambda: "alpha" not in _fs(end)["ending"], 8), "dropped after KEEP"


def test_the_fleet_state_can_be_built_while_the_app_lock_is_held(end):
    """signal() (a widget hidden — the first run's desk step) builds the state under app.lock, and with a live session that
    reaches fleet_state() (build_state → with_state → live_states), whose `ending` reads under the same lock: with a plain
    Lock the request hung for good and AFOS froze (E2E afos, 2026-12-12: "Start: the full desk" answered nothing). The
    app lock must be reentrant for the thread that holds it."""
    done = threading.Event()

    def read():
        with end["app"].lock:
            end["app"].fleet_state()
        done.set()

    threading.Thread(target=read, daemon=True).start()
    assert done.wait(10), "fleet_state() under app.lock did not return within 10 s — the lock is not reentrant"
