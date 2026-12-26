"""CFG-1766 (the user 2026-12-25: "for a few minutes before and a few seconds after the afos reload all sessions showed "no
session" gave me a big scare"): a session probe that fails or is too slow — `fleet-session.sh list` here, the other machine's
snapshot over the hop — never turns the sessions on screen into "no session". The last good list stays, every session in it
marked "status unknown — probe slow (<why>)", and after STALE_LONG s the label says how long; a session goes only when a probe
that ANSWERED does not list it. Each failure is one line in the server log with its duration and reason, rate-limited.
aos/probe.py is the one distinction; the server, aos/machines.py and tools/session_snapshot.py go through it. Offline: the
stub fleet-session.sh of test_dialog_round, the fake runner of test_machines, a fixture snapshot box."""
import json
import os
import stat

import pytest

import server
from aos import machines, probe
from test_dialog_round import FS_STUB
from test_machines import CONFIG, SNAP, Fake, ran, sync_bg
from test_session_snapshot import box  # noqa: F401 — the snapshot CLI against fixture files


# ---- aos/probe.py: the one "probe ok / probe failed" distinction ----
def _probe(clock, lines):
    return probe.Probe("fleet-session.sh list", log=lines.append, now=lambda: clock[0])


def test_a_failed_probe_after_a_good_one_keeps_the_last_list_marked_status_unknown():
    clock, lines = [1000.0], []
    p = _probe(clock, lines)
    good = {"alpha": {"status": "idle", "pid": 21, "context": 20}}
    assert p.ok(good, 0.6) == good and p.mark() is None and not p.failing
    clock[0] = 1010.0
    kept = p.failed("no answer within 30 s", 30.2)
    assert kept == good, "the last good list, not an empty one"
    m = p.mark()
    print(m)
    assert m["since"] == 1010.0 and m["why"] == "no answer within 30 s" and m["fails"] == 1
    assert m["label"] == "status unknown — probe slow (no answer within 30 s)", m["label"]
    shown = probe.marked(kept, m)
    assert shown["alpha"]["stale"] == m and shown["alpha"]["pid"] == 21 and "stale" not in good["alpha"], "a marked copy; the kept list untouched"


def test_a_stale_state_never_lasts_silently_after_five_minutes_the_label_says_how_long():
    clock, lines = [1000.0], []
    p = _probe(clock, lines)
    p.ok({"a": {"pid": 1}})
    p.failed("exit 1: boom", 0.2)
    clock[0] = 1000.0 + probe.STALE_LONG - 1
    assert p.mark()["label"] == "status unknown — probe slow (exit 1: boom)"
    clock[0] = 1000.0 + 7 * 60 + 5
    assert p.mark()["label"] == "status unknown for 7 min — probe slow (exit 1: boom)", p.mark()["label"]
    clock[0] = 1000.0 + 2 * 3600 + 5 * 60
    assert p.mark()["label"] == "status unknown for 2 h 5 min — probe slow (exit 1: boom)", p.mark()["label"]
    assert p.mark(now=1000.0 + 360)["label"].startswith("status unknown for 6 min"), "a caller's own clock"


def test_only_a_probe_that_answered_ends_a_session_and_a_first_failure_has_nothing_to_keep():
    clock, lines = [1000.0], []
    p = _probe(clock, lines)
    assert p.failed("no answer within 30 s", 30.0) is None, "never answered yet: nothing known"
    p.ok({"a": {"pid": 1}, "b": {"pid": 2}})
    p.failed("x", 1.0)
    assert set(p.last) == {"a", "b"}
    assert p.ok({"a": {"pid": 1}}) == {"a": {"pid": 1}} and p.mark() is None, "the probe answered: b is gone, the mark too"


def test_each_failure_is_one_log_line_with_its_duration_and_reason_rate_limited():
    clock, lines = [1000.0], []
    p = _probe(clock, lines)
    p.ok({"a": {"pid": 1}}, 0.5)
    assert lines == [], "a good probe says nothing"
    p.failed("no answer within 30 s", 30.04)
    assert lines == ["probe fleet-session.sh list failed after 30.0 s: no answer within 30 s — the last 1 session(s) stay on screen, status unknown"], lines
    for t in (1010.0, 1020.0, 1030.0):
        clock[0] = t
        p.failed("no answer within 30 s", 30.0)
    assert len(lines) == 1, "rate-limited: at most one line per LOG_EVERY s"
    clock[0] = 1000.0 + probe.LOG_EVERY
    p.failed("exit 1: boom", 0.3)
    assert len(lines) == 2 and lines[1].startswith("probe fleet-session.sh list failed after 0.3 s: exit 1: boom") and "(3 more failures since the last line)" in lines[1], lines
    clock[0] = 1100.0
    p.ok({"a": {"pid": 1}}, 0.7)
    assert len(lines) == 3 and lines[2] == "probe fleet-session.sh list answered again after 5 failures over 100 s (0.7 s)", lines


def test_the_reason_is_short_a_timeout_its_seconds_an_exit_its_code_and_last_line():
    assert probe.why_of(None, "no confirmation within 30 s — the driver is still at work; its console (or its late verdict) decides", 30.01) == "no answer within 30 s"
    assert probe.why_of(None, "fleet-session.sh not found at /x/fleet-session.sh", 0.0) == "fleet-session.sh not found at /x/fleet-session.sh"
    assert probe.why_of(1, "warn\nfleet-session: boom\n", 0.2) == "exit 1: fleet-session: boom"
    assert probe.why_of(2, "", 0.2) == "exit 2"
    assert len(probe.why_of(1, "x" * 500, 0.1)) <= probe.WHY_MAX


# ---- the server: fleet-state, a session's view and the desk's tiles keep the last good list ----
@pytest.fixture
def app(tmp_path, monkeypatch):
    for k in ("GPI_STATE", "AFD_URL", "AFD_TOKEN", "CONTEXT_BUDGET_DIR", "LOOP_STATE_DIR", "CARE_FILE", "CARE_AFK_FILE", "LOOP_STATUS_FILE"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = tmp_path / "fs.sh"
    fs.write_text(FS_STUB)
    fs.chmod(fs.stat().st_mode | stat.S_IEXEC)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: busy, pid 11, context 40 %\nalpha: idle, pid 21, context 20 %\n")
    fleet = tmp_path / "fleet"
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "setup" / "config" / "fleet-session-confidential.conf").write_text("")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n"
        "| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n| alpha | P1 | — | `~/alpha` | x | w | code | active | n |\n")
    for d in ("c", "alpha"):
        (tmp_path / d).mkdir()
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    a = server.make_server(cfg).RequestHandlerClass.app
    monkeypatch.setattr(a, "session_record", lambda pid: {"status": "idle", "sessionId": f"s-{pid}"}, raising=False)
    monkeypatch.setattr(a, "transcript_for", lambda pid: None)
    lines = []
    a.probe.log = lines.append
    a.lines = lines
    a.tmp = tmp_path
    return a


def _again(a):
    a._cache.pop("sessions", None)   # the list is cached 10 s: the next read probes again


def test_a_failed_list_after_a_good_one_keeps_every_session_live_and_marked_in_fleet_state(app):
    fs = app.fleet_state()
    assert fs["sessions"]["alpha"]["live"] is True and fs["sessions"]["alpha"]["stale"] is None
    (app.tmp / "list.txt").unlink()   # the stub's `cat` fails: fleet-session.sh list exits non-zero
    _again(app)
    fs = app.fleet_state()
    s = fs["sessions"]
    print({n: (x["live"], x.get("stale")) for n, x in s.items()}, fs["sessions_read"])
    assert fs["sessions_read"] is False, "still said: the list did not answer (CFG-1391)"
    assert s["alpha"]["live"] is True and s["cfg-agent-fleet"]["live"] is True, "never 'no session' on a failed probe"
    assert s["alpha"]["stale"]["label"].startswith("status unknown — probe slow (exit "), s["alpha"]["stale"]
    assert fs["probe"]["ok"] is False and fs["probe"]["label"] == s["alpha"]["stale"]["label"]
    assert len(app.lines) == 1 and app.lines[0].startswith("probe fleet-session.sh list failed after ") and "exit " in app.lines[0], app.lines


def test_a_failed_list_keeps_the_sessions_view_and_tile_live_and_marked(app):
    app.sessions()
    (app.tmp / "list.txt").unlink()
    _again(app)
    v = app.session_view("alpha")
    assert v["live"] and v["live"]["stale"]["label"].startswith("status unknown — probe slow"), v["live"]
    item = next(i for i in app.build_state()["items"]["projects"] if i["name"] == "alpha")
    assert item["live"] and item["live"]["stale"]["label"].startswith("status unknown — probe slow"), item["live"]


def test_a_list_that_answered_without_the_session_ends_it_and_clears_the_marks(app):
    app.sessions()
    (app.tmp / "list.txt").unlink()
    _again(app)
    assert app.fleet_state()["sessions"]["alpha"]["live"] is True
    (app.tmp / "list.txt").write_text("cfg-agent-fleet: busy, pid 11, context 40 %\n")
    _again(app)
    fs = app.fleet_state()
    assert "alpha" not in fs["sessions"] or fs["sessions"]["alpha"]["live"] is False, "the probe answered without it: gone"
    assert fs["sessions"]["cfg-agent-fleet"]["stale"] is None and fs["probe"] == {"ok": True}
    assert app.lines[-1].startswith("probe fleet-session.sh list answered again after 1 failures"), app.lines


def test_a_timed_out_list_is_logged_with_its_seconds(app, monkeypatch):
    app.sessions()
    monkeypatch.setattr(app.fleet_client, "_call", lambda *a, **k: (None, "", "no confirmation within 30 s — the driver is still at work; its console (or its late verdict) decides"))
    _again(app)
    s = app.fleet_state()["sessions"]["alpha"]
    assert s["live"] is True and s["stale"]["why"].startswith("no answer within "), s["stale"]


# ---- the other machine: its snapshot's own probe failed, or the hop did not answer ----
def test_a_remote_snapshot_whose_list_failed_keeps_that_machines_last_sessions_marked():
    answers = {"snap": ran(out=json.dumps(SNAP))}
    fake = Fake({("z8", "snapshot"): lambda p: answers["snap"]})
    clock, lines = [1000.0], []
    m = machines.Machines(CONFIG, runner=fake, now=lambda: clock[0], log=lines.append)
    out = m.remote_sessions({}, sync_bg)
    assert sorted(out) == ["lab@z8", "notes@z8", "secret@z8"] and all(s["stale"] is None for s in out.values())
    failed = dict(SNAP, sessions=[], errors=["fleet-session.sh list could not run: Command '…' timed out after 30 seconds"],
                  probe={"ok": False, "why": "no answer within 30 s", "s": 30.0})
    answers["snap"] = ran(out=json.dumps(failed))
    clock[0] = 1010.0
    out = m.remote_sessions({}, sync_bg)
    print({k: s["stale"] for k, s in out.items()})
    assert sorted(out) == ["lab@z8", "notes@z8", "secret@z8"], "the Z8 answered, its list did not: its last sessions stay"
    assert all(s["reachable"] is True for s in out.values()), "the machine itself answered"
    assert all(s["stale"]["label"] == "status unknown — probe slow (Z8: no answer within 30 s)" for s in out.values()), out["lab@z8"]["stale"]
    assert len(lines) == 1 and lines[0].startswith("probe Z8 snapshot failed after 30.0 s: Z8: no answer within 30 s"), lines
    # a snapshot from before CFG-1766 (no `probe`) whose list failed: the same, from its error
    old = dict(SNAP, sessions=[], errors=["fleet-session.sh list exited 4: boom"])
    answers["snap"] = ran(out=json.dumps(old))
    assert sorted(m.remote_sessions({}, sync_bg)) == ["lab@z8", "notes@z8", "secret@z8"]
    # its list answered without lab: lab is gone, the others unmarked
    answers["snap"] = ran(out=json.dumps(dict(SNAP, sessions=[s for s in SNAP["sessions"] if s["project"] != "lab"], probe={"ok": True})))
    out = m.remote_sessions({}, sync_bg)
    assert sorted(out) == ["notes@z8", "secret@z8"] and all(s["stale"] is None for s in out.values())


def test_an_unreachable_machine_keeps_its_sessions_grey_and_marked_status_unknown():
    fake = Fake({("z8", "snapshot"): ran(out=json.dumps(SNAP))})
    clock, lines = [1000.0], []
    m = machines.Machines(CONFIG, runner=fake, now=lambda: clock[0], log=lines.append)
    m.remote_sessions({}, sync_bg)
    fake.down.add("z8")
    clock[0] = 1000.0 + 6 * 60
    m.remote_sessions({}, sync_bg)
    clock[0] = 1000.0 + 12 * 60
    out = m.remote_sessions({}, sync_bg)
    assert all(s["reachable"] is False for s in out.values()) and sorted(out) == ["lab@z8", "notes@z8", "secret@z8"]
    lab = out["lab@z8"]["stale"]
    assert lab["label"].startswith("status unknown for 6 min — probe slow (") and "No route to host" in lab["label"], lab
    assert len(lines) == 2 and "No route to host" in lines[0], lines   # two failures LOG_EVERY apart: two lines


# ---- tools/session_snapshot.py: the snapshot says whether its own list answered ----
def test_the_snapshot_says_its_probe_answered(box):  # noqa: F811
    rc, j = box["run"]("--snapshot")
    assert rc == 0 and j["probe"]["ok"] is True and isinstance(j["probe"]["s"], (int, float)), j.get("probe")


def test_a_snapshot_whose_list_failed_says_so_beside_the_error(box):  # noqa: F811
    box["fs"].write_text("#!/usr/bin/env bash\necho 'fleet-session: boom' >&2; exit 4\n")
    rc, j = box["run"]("--snapshot")
    assert rc == 0 and j["sessions"] == [] and j["probe"]["ok"] is False and j["probe"]["why"] == "exit 4: fleet-session: boom", j.get("probe")
    assert j["v"] == 1, "the envelope's version is unchanged: an older AFOS reads it as before"
