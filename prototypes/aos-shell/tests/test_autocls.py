"""AFOS's automatic cls (CFG-1242 S2): the rules (aos/autocls.py), the flag the session's own hooks read, the Settings
behind it, and the server's part — the ticker that writes the flags, GET /api/fleet-state's view of them, POST
/api/autocls/settings and POST /api/session/<p>/autocls (postpone). Every path points at tmp_path: no real ~/.afd-autocls.d,
~/.afd-care-default, sidecar, record or session is read or written, and nothing is ever typed — AFOS records, the session
acts (lib-autocls.sh; setup/tests/test-autocls.sh covers that side with the same flag format)."""
import json
import os
import stat
import threading
import time
import urllib.error
import urllib.request

import pytest

import server
from aos import autocls as ac

FS_STUB = """#!/usr/bin/env bash
case "$1" in
  list) cat "$STUB/list.txt" ;;
  *) exit 2 ;;
esac
"""
NOW = int(time.time())   # the ticker is driven with this clock; the page's view uses the server's real one — the same minute
MS = 1000


def _exe(path, text):
    path.write_text(text)
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    return path


def flag(state="countdown", sid="s-alpha", pct=83, reason="", at=NOW, ends="", turn_at="", postponed=0, woken_at=""):
    return {"state": state, "sid": sid, "pct": pct, "reason": reason, "at": at, "ends": ends, "turn_at": turn_at,
            "postponed": postponed, "woken_at": woken_at}


# ---- the pure rules ----
def test_the_switch_off_an_exempt_session_or_no_context_gives_no_flag_and_drops_a_countdown():
    assert ac.decide(None, "s", 85, "busy", 0, NOW, on=False, exempt=False) is None
    assert ac.decide(flag(), "s-alpha", 85, "busy", 0, NOW, on=False, exempt=False) is None, "the switch went off: the countdown goes"
    assert ac.decide(flag(), "s-alpha", 85, "busy", 0, NOW, on=True, exempt=True) is None, "under care or looping: left to them"
    assert ac.decide(None, "s", None, "idle", 0, NOW, on=True, exempt=False) is None


def test_eighty_percent_starts_a_ten_second_countdown_that_turns_due():
    f = ac.decide(None, "s-alpha", 81, "busy", 3, NOW, on=True, exempt=False)
    print(f)
    assert f["state"] == "countdown" and f["ends"] == NOW + 10 and f["sid"] == "s-alpha" and f["pct"] == 81 and f["postponed"] == 0
    assert ac.decide(f, "s-alpha", 82, "busy", 4, NOW + 9, on=True, exempt=False) == dict(f, pct=82), "still running: the clock stays"
    d = ac.decide(f, "s-alpha", 82, "idle", 4, NOW + 10, on=True, exempt=False)
    assert d["state"] == "due" and d["reason"] == "countdown" and d["at"] == NOW + 10, d
    assert ac.decide(None, "s", 79, "idle", 0, NOW, on=True, exempt=False) is None, "below 80: no countdown"


def test_sixty_percent_and_idle_fifteen_minutes_is_due_at_once_ninety_too():
    assert ac.decide(None, "s", 61, "idle", 15 * 60, NOW, on=True, exempt=False)["reason"] == "idle"
    assert ac.decide(None, "s", 61, "idle", 15 * 60 - 1, NOW, on=True, exempt=False) is None, "idle a second short: not yet"
    assert ac.decide(None, "s", 61, "busy", 99_999, NOW, on=True, exempt=False) is None, "busy is not idle"
    assert ac.decide(None, "s", 61, "waiting", 99_999, NOW, on=True, exempt=False) is None, "waiting at a dialog is not idle"
    assert ac.decide(None, "s", 59, "idle", 99_999, NOW, on=True, exempt=False) is None, "below 60: never by idleness"
    assert ac.decide(None, "s", 90, "busy", 0, NOW, on=True, exempt=False)["reason"] == "immediate", "90 %: at once, no countdown"
    assert ac.decide(flag(), "s-alpha", 90, "busy", 0, NOW + 2, on=True, exempt=False)["reason"] == "immediate", "a countdown overtaken by 90 %"
    assert ac.decide(flag(), "s-alpha", 84, "idle", 16 * 60, NOW + 2, on=True, exempt=False)["reason"] == "idle", "idle 15 min beats a countdown"


def test_a_postponed_flag_is_the_hooks_business_until_the_rules_say_otherwise():
    p = flag("postponed", postponed=1)
    assert ac.decide(p, "s-alpha", 85, "busy", 0, NOW, on=True, exempt=False) == dict(p, pct=85), "kept: the turn's end turns it due"
    assert ac.decide(p, "s-alpha", 85, "idle", 16 * 60, NOW, on=True, exempt=False)["reason"] == "idle", "idle 15 min still applies"
    assert ac.decide(p, "s-alpha", 70, "busy", 0, NOW, on=True, exempt=False) is None, "compaction below 80: forgotten"


def test_due_woken_and_running_are_kept_until_the_session_is_cleared_or_the_cls_never_comes():
    for st in ("due", "woken", "running"):
        f = flag(st, reason="countdown", woken_at=NOW)
        assert ac.decide(f, "s-alpha", 85, "busy", 0, NOW + 60, on=True, exempt=False) == f, st
    for st in ("woken", "running"):
        f = flag(st, reason="countdown", woken_at=NOW)
        assert ac.decide(f, "s-alpha", 85, "busy", 0, NOW + 60, on=False, exempt=True) == f, f"{st}: the session was told — its business"
    assert ac.decide(flag("due"), "s-alpha", 85, "busy", 0, NOW + 1, on=False, exempt=False) is None, "an untold due goes with the switch"
    assert ac.decide(flag("due"), "s-alpha", 85, "busy", 0, NOW + 1, on=True, exempt=True) is None, "or when care or a loop takes the session"
    assert ac.decide(flag("running", woken_at=NOW), "s-NEW", 20, "idle", 0, NOW + 60, on=True, exempt=False) is None, "another sid: that cls happened"
    assert ac.decide(flag("running", woken_at=NOW), "s-NEW", 85, "busy", 0, NOW + 60, on=True, exempt=False)["state"] == "countdown", \
        "another sid at 85 %: the rules start over at once"
    assert ac.decide(flag("running", woken_at=NOW), "s-alpha", 85, "idle", 0, NOW + ac.RUNNING_TTL + 1, on=True, exempt=False)["state"] == "countdown", \
        "a cls that never came: dropped, the rules apply again"


def test_the_flag_file_is_the_hooks_format(tmp_path):
    d = str(tmp_path / ".afd-autocls.d")
    assert ac.read_flag(d, 21) is None
    ac.write_flag(d, 21, flag("due", reason="idle"))
    text = (tmp_path / ".afd-autocls.d" / "21").read_text()
    print(text)
    assert text == f"state=due\nsid=s-alpha\npct=83\nreason=idle\nat={NOW}\nends=\nturn_at=\npostponed=0\nwoken_at=\n"
    assert ac.read_flag(d, 21) == flag("due", reason="idle")
    (tmp_path / ".afd-autocls.d" / "21").write_text(f"state=woken\nsid=s-alpha\npct=83\nreason=idle\nat={NOW}\nends=\nturn_at=\npostponed=0\nwoken_at={NOW + 5}\n")
    assert ac.read_flag(d, 21)["woken_at"] == NOW + 5, "what the hooks wrote reads back"
    assert ac.flag_pids(d) == [21]
    ac.remove_flag(d, 21)
    assert ac.read_flag(d, 21) is None and ac.flag_pids(d) == []
    assert ac.read_flag(d, "x; rm") is None


def test_idle_seconds_come_from_the_records_status_clock():
    assert ac.idle_seconds({"status": "idle", "statusUpdatedAt": (NOW - 700) * MS}, NOW) == 700
    assert ac.idle_seconds({"status": "busy", "statusUpdatedAt": (NOW - 700) * MS}, NOW) is None
    assert ac.idle_seconds({"status": "idle"}, NOW) is None and ac.idle_seconds({}, NOW) is None


def test_the_view_the_page_gets():
    assert ac.view(None, NOW) is None
    v = ac.view(flag(ends=NOW + 10), NOW + 3)
    print(v)
    assert v == {"state": "countdown", "reason": None, "pct": 83, "postponed": 0, "ends_in": 7}
    assert ac.view(flag(ends=NOW + 10), NOW + 30)["ends_in"] == 0
    assert ac.view(flag("running", reason="idle", postponed=1), NOW) == {"state": "running", "reason": "idle", "pct": 83, "postponed": 1}


def test_settings_default_off_and_validate(tmp_path):
    p = str(tmp_path / "autocls.json")
    assert ac.load_settings(p) == {"auto_cls": False, "care_threshold": None}
    s, why = ac.save_settings(p, {"auto_cls": True})
    assert why is None and s == {"auto_cls": True, "care_threshold": None} and ac.load_settings(p)["auto_cls"] is True
    s, why = ac.save_settings(p, {"care_threshold": "85"})
    assert why is None and s == {"auto_cls": True, "care_threshold": 85}
    s, why = ac.save_settings(p, {"care_threshold": None})
    assert why is None and s["care_threshold"] is None
    for bad in ({"care_threshold": 95}, {"care_threshold": 49}, {"care_threshold": "x"}, {"auto_cls": "yes"}, [], {"bogus": 1}):
        s, why = ac.save_settings(p, bad)
        assert s is None and why, bad
    (tmp_path / "autocls.json").write_text("garbage")
    assert ac.load_settings(p) == {"auto_cls": False, "care_threshold": None}


def test_the_care_limit_range_starts_at_50(tmp_path):
    """CFG-1458: care's restart limit is 50–90, as lib-care.sh takes it."""
    p, f = str(tmp_path / "autocls.json"), str(tmp_path / ".afd-care-default")
    got = {v: ac.save_settings(p, {"care_threshold": v}) for v in (50, "55", 49)}
    print(got)
    assert got[50] == ({"auto_cls": False, "care_threshold": 50}, None) and got["55"][0]["care_threshold"] == 55
    assert got[49][0] is None and "50 to 90" in got[49][1]
    assert ac.read_care_default(f, {"CARE_DEFAULT_THRESHOLD": "50"}) == 50, "the machine's 50 is care's default"
    ac.write_care_default(f, 50)
    assert ac.read_care_default(f, {"CARE_DEFAULT_THRESHOLD": "80"}) == 50, "AFOS's 50 beats the machine's 80"
    (tmp_path / ".afd-care-default").write_text("49\n")
    assert ac.read_care_default(f, {"CARE_DEFAULT_THRESHOLD": "80"}) == 80, "49 is out of range: the machine's 80 rules"


def test_cares_default_file_wins_over_the_env(tmp_path):
    f = str(tmp_path / ".afd-care-default")
    assert ac.read_care_default(f, {}) is None and ac.read_care_default(f, {"CARE_DEFAULT_THRESHOLD": "80"}) == 80
    ac.write_care_default(f, 85)
    assert (tmp_path / ".afd-care-default").read_text() == "85\n"
    assert ac.read_care_default(f, {"CARE_DEFAULT_THRESHOLD": "80"}) == 85
    (tmp_path / ".afd-care-default").write_text("95\n")
    assert ac.read_care_default(f, {"CARE_DEFAULT_THRESHOLD": "80"}) == 80, "an invalid file leaves the env"
    ac.write_care_default(f, None)
    assert not os.path.exists(f)


# ---- the server: the ticker, the view, the settings, the postpone ----
@pytest.fixture
def shell(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR", "CARE_DEFAULT_FILE"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", FS_STUB)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 41 %\nalpha: busy, pid 21, context 83 %\n"
                                       "lab: idle, pid 31, context 65 %\nsimopt: idle, pid 41, context 92 %\n")
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| alpha | P1 | — | `~/alpha` | x | w | code | active | n |\n| lab | P1 | — | `~/lab` | x | w | code | active | n |\n"
        "| simopt | P2 | — | `~/simopt` | x | w | code | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    for d in ("c", "alpha", "lab", "simopt", ".claude"):
        (tmp_path / d).mkdir()
    for sid, pct in (("s-coord", 41), ("s-alpha", 83), ("s-cru", 65), ("s-sim", 92)):
        (tmp_path / ".claude" / f".context-budget-{sid}.json").write_text(json.dumps({"pct": pct, "remaining": 100 - pct, "size": 1000000, "used_k": pct * 10}))
    records = {11: {"status": "idle", "sessionId": "s-coord", "statusUpdatedAt": (NOW - 3600) * MS},
               21: {"status": "busy", "sessionId": "s-alpha", "statusUpdatedAt": (NOW - 5) * MS},
               31: {"status": "idle", "sessionId": "s-cru", "statusUpdatedAt": (NOW - 16 * 60) * MS},
               41: {"status": "idle", "sessionId": "s-sim", "statusUpdatedAt": (NOW - 5) * MS}}
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "session_record", lambda pid: records.get(pid), raising=False)
    monkeypatch.setattr(app, "transcript_for", lambda pid: None)
    monkeypatch.setattr(app, "pid_alive", lambda pid: pid in records, raising=False)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "app": app, "records": records,
           "flags": str(tmp_path / ".afd-autocls.d")}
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


def states(shell):
    return {p: (ac.read_flag(shell["flags"], p) or {}).get("state") for p in (11, 21, 31, 41)}


def test_off_by_default_the_ticker_writes_nothing_and_the_page_sees_the_switch(shell):
    shell["app"].autocls_tick(NOW)
    fs = _get(shell["base"] + "/api/fleet-state")
    print(fs["autocls"], {n: (s["autocls"], s.get("idle_s")) for n, s in fs["sessions"].items()})
    assert fs["autocls"] == {"on": False, "care_threshold": None} and fs["care_default"] is None
    assert all(s["autocls"] is None for s in fs["sessions"].values()) and not os.path.exists(shell["flags"])
    assert fs["sessions"]["lab"]["idle_s"] >= 16 * 60 - 5 and fs["sessions"]["alpha"]["idle_s"] is None, "idle time comes with every live session"


def test_switched_on_the_ticker_applies_the_rules_per_session(shell):
    code, r = _post(shell["base"] + "/api/autocls/settings", {"auto_cls": True})
    assert code == 200 and r["ok"] and r["settings"]["auto_cls"] is True
    shell["app"].autocls_tick(NOW)
    st = states(shell)
    print(st)
    assert st == {11: None, 21: "countdown", 31: "due", 41: "due"}, "41 %: nothing; 83 % busy: a countdown; 65 % idle 16 min: due; 92 %: due at once"
    f21, f31, f41 = (ac.read_flag(shell["flags"], p) for p in (21, 31, 41))
    assert f21["ends"] == NOW + 10 and f21["sid"] == "s-alpha" and f31["reason"] == "idle" and f41["reason"] == "immediate"
    fs = _get(shell["base"] + "/api/fleet-state")
    v = fs["sessions"]["alpha"]["autocls"]
    print(v, fs["sessions"]["lab"]["autocls"])
    assert v["state"] == "countdown" and 0 <= v["ends_in"] <= 10 and v["pct"] == 83
    assert fs["sessions"]["lab"]["autocls"]["state"] == "due" and fs["sessions"]["cfg-agent-fleet"]["autocls"] is None
    shell["app"].autocls_tick(NOW + 11)
    assert states(shell)[21] == "due" and ac.read_flag(shell["flags"], 21)["reason"] == "countdown", "the countdown ran out"


def test_care_and_the_loop_keep_their_sessions(shell):
    _post(shell["base"] + "/api/autocls/settings", {"auto_cls": True})
    (shell["tmp"] / ".afd-care").write_text("active 1796342621 11 cfg-agent-fleet s-coord 80 alpha\n")
    (shell["tmp"] / ".afd-loop.d").mkdir()
    (shell["tmp"] / ".afd-loop.d" / "41").write_text("state=active\npid=41\nproject=simopt\n")
    shell["records"][11]["statusUpdatedAt"] = (NOW - 3600) * MS
    (shell["tmp"] / ".claude" / ".context-budget-s-coord.json").write_text(json.dumps({"pct": 88, "remaining": 12, "size": 1000000, "used_k": 880}))
    shell["app"].autocls_tick(NOW)
    st = states(shell)
    print(st)
    assert st == {11: None, 21: None, 31: "due", 41: None}, "the caretaker (88 %, idle an hour), alpha under care and simopt looping are left alone; lab is not"
    ac.write_flag(shell["flags"], 41, flag("running", sid="s-sim", reason="immediate", woken_at=NOW))
    (shell["tmp"] / ".afd-care").write_text("active 1796342621 11 cfg-agent-fleet s-coord 80\n")   # every live session
    shell["app"].autocls_tick(NOW + 1)
    st = states(shell)
    print(st)
    assert st[31] is None, "care took lab before it was told: its due flag goes, care's limit rules"
    assert st[41] == "running", "a session already told keeps its flag: that cls is in its hands"


def test_a_countdown_is_dropped_when_care_takes_the_session_or_the_switch_goes_off(shell):
    _post(shell["base"] + "/api/autocls/settings", {"auto_cls": True})
    shell["app"].autocls_tick(NOW)
    assert states(shell)[21] == "countdown"
    (shell["tmp"] / ".afd-care").write_text("active 1796342621 11 cfg-agent-fleet s-coord 80 alpha\n")
    shell["app"].autocls_tick(NOW + 1)
    assert states(shell)[21] is None, "care took alpha: its countdown goes"
    (shell["tmp"] / ".afd-care").unlink()
    shell["app"].autocls_tick(NOW + 2)
    assert states(shell)[21] == "countdown"
    _post(shell["base"] + "/api/autocls/settings", {"auto_cls": False})
    shell["app"].autocls_tick(NOW + 3)
    assert states(shell) == {11: None, 21: None, 31: None, 41: None}, "the switch off: every countdown and due flag of the rules goes"


def test_a_click_postpones_the_countdown_once(shell):
    _post(shell["base"] + "/api/autocls/settings", {"auto_cls": True})
    shell["app"].autocls_tick(NOW)
    code, r = _post(shell["base"] + "/api/session/alpha/autocls", {"op": "postpone"})
    f = ac.read_flag(shell["flags"], 21)
    print(code, r, f)
    assert code == 200 and r["ok"] and f["state"] == "postponed" and f["postponed"] == 1 and f["turn_at"] == ""
    shell["app"].autocls_tick(NOW + 30)
    assert states(shell)[21] == "postponed", "the ticker leaves it to the hooks (the next turn's end)"
    code, r = _post(shell["base"] + "/api/session/alpha/autocls", {"op": "postpone"})
    assert code == 409 and not r["ok"], "once: a second click changes nothing"
    code, r = _post(shell["base"] + "/api/session/lab/autocls", {"op": "postpone"})
    assert code == 200 and ac.read_flag(shell["flags"], 31)["state"] == "postponed", "a due flag not yet woken can still be postponed"
    ac.write_flag(shell["flags"], 31, flag("running", sid="s-cru", reason="idle"))
    code, r = _post(shell["base"] + "/api/session/lab/autocls", {"op": "postpone"})
    assert code == 409 and "already" in r["error"], "too late once the session was told"
    code, r = _post(shell["base"] + "/api/session/cfg-agent-fleet/autocls", {"op": "postpone"})
    assert code == 404
    code, r = _post(shell["base"] + "/api/session/alpha/autocls", {"op": "bogus"})
    assert code == 400
    fs = _get(shell["base"] + "/api/fleet-state")
    assert fs["sessions"]["alpha"]["autocls"]["state"] == "postponed" and fs["sessions"]["alpha"]["autocls"]["postponed"] == 1


def test_a_cleared_session_and_a_gone_pid_lose_their_flags(shell):
    _post(shell["base"] + "/api/autocls/settings", {"auto_cls": True})
    ac.write_flag(shell["flags"], 21, flag("running", sid="s-old", reason="countdown", woken_at=NOW))
    ac.write_flag(shell["flags"], 999, flag("due", sid="s-gone"))
    shell["app"].autocls_tick(NOW)
    st = states(shell)
    print(st, ac.flag_pids(shell["flags"]))
    assert st[21] == "countdown", "alpha's old flag (another sid) went, and at 83 % the rules start again"
    assert 999 not in ac.flag_pids(shell["flags"]), "a pid that is gone loses its flag"


def test_the_care_limit_setting_writes_the_fleets_default_file(shell):
    code, r = _post(shell["base"] + "/api/autocls/settings", {"care_threshold": 85})
    assert code == 200 and r["settings"]["care_threshold"] == 85
    assert (shell["tmp"] / ".afd-care-default").read_text() == "85\n", "lib-care.sh reads this before the machine's env"
    assert _get(shell["base"] + "/api/fleet-state")["care_default"] == 85
    code, r = _post(shell["base"] + "/api/autocls/settings", {"care_threshold": None})
    assert code == 200 and not (shell["tmp"] / ".afd-care-default").exists()
    code, r = _post(shell["base"] + "/api/autocls/settings", {"care_threshold": 95})
    assert code == 400 and not r["ok"]
    code, r = _post(shell["base"] + "/api/autocls/settings", {"auto_cls": "yes"})
    assert code == 400
    code, r = _post(shell["base"] + "/api/autocls/settings", {"care_threshold": 50})   # CFG-1458: 50–90
    assert code == 200 and (shell["tmp"] / ".afd-care-default").read_text() == "50\n", r
    code, r = _post(shell["base"] + "/api/autocls/settings", {"care_threshold": 49})
    assert code == 400 and not r["ok"], r


def test_a_test_copy_refuses_the_settings_and_the_postpone(shell):
    shell["app"].cfg.host_actions = False
    for path, body in (("/api/autocls/settings", {"auto_cls": True}), ("/api/session/alpha/autocls", {"op": "postpone"})):
        code, r = _post(shell["base"] + path, body)
        assert r["ok"] is False and "test copy" in r["error"], f"{path}: {r}"
    assert not os.path.exists(shell["flags"]) and not (shell["tmp"] / ".afd-care-default").exists()
    assert ac.load_settings(os.path.join(shell["app"].cfg.state_dir, "autocls.json"))["auto_cls"] is False
