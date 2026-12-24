"""The persona badge (UN-092, CFG-1225): the state names the active persona and whether it is working (the Coordinator
session busy); the persona overlay switches it, kept in state/ and shared by every desktop."""
import json
import stat
import threading
import urllib.error
import urllib.request

import pytest

import server

STUB = """#!/usr/bin/env bash
case "$1" in
  list) s=$(cat "$STUB_STATUS"); [ -n "$s" ] && printf 'cfg-agent-fleet: %s, pid 11, context 40 %%\\n' "$s"; printf 'demo: idle, pid 13, context 20 %%\\n' ;;
  read) echo "a reply" ;;
  *) exit 2 ;;
esac
"""


@pytest.fixture
def live(tmp_path, monkeypatch):
    script = tmp_path / "fs.sh"
    script.write_text(STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    status = tmp_path / "status"
    status.write_text("busy")
    monkeypatch.setenv("STUB_STATUS", str(status))
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| demo | P1 | — | `~/demo` | x | w | code | active | n |\n"
        "| cfg-agent-fleet | P0 | — | `~/cfg-agent-fleet` | x | w | code | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text(
        "## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n| P1 | Ann Ex | Friend | Active | |\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{httpd.server_address[1]}", app, status, cfg
    httpd.shutdown()


def _state(base):
    with urllib.request.urlopen(base + "/api/state", timeout=10) as r:
        return json.loads(r.read())


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def test_state_names_the_coordinator_as_the_active_persona_by_default(live):
    base, *_ = live
    st = _state(base)
    assert st["persona"]["active"] == "persona:coordinator", st["persona"]
    # the five roles (Q-1327-2); none of them is kept to some desktops
    assert sorted(p["id"] for p in st["items"]["team"]) == ["persona:coder", "persona:companion", "persona:coordinator",
                                                           "persona:designer", "persona:legal"]


def test_persona_works_while_the_coordinator_session_is_busy(live):
    base, app, status, _ = live
    seen = {}
    for s in ("busy", "shell", "idle", "waiting", ""):   # "" = the Coordinator session is not running
        status.write_text(s)
        app._cache.pop("sessions", None)
        seen[s or "not running"] = _state(base)["persona"]["working"]
    # CFG-1736: "shell" = the turn is over, only a background job runs — idle, as Claude Code's own prompt shows it
    assert seen == {"busy": True, "shell": False, "idle": False, "waiting": False, "not running": False}, seen


def test_get_persona_is_the_badges_light_poll(live):
    base, app, status, _ = live
    seen = []
    for s in ("busy", "idle"):
        status.write_text(s)
        app._cache.pop("sessions", None)
        with urllib.request.urlopen(base + "/api/persona", timeout=10) as r:
            seen.append((r.status, json.loads(r.read())))
    assert seen == [(200, {"active": "persona:coordinator", "working": True}), (200, {"active": "persona:coordinator", "working": False})], seen


def test_working_does_not_depend_on_the_desktops_filter(live):
    base, *_ = live
    none = {"families": [], "groups": None, "calendars": None, "categories": None, "include": []}
    code, r = _post(base + "/api/desktops/filter", {"id": "default", "filter": none})
    st = _state(base)
    assert code == 200 and r["ok"], r
    assert [p["name"] for p in st["items"]["projects"]] == [] and st["persona"]["working"] is True, st["persona"]


def test_switching_persona_is_kept_and_shared_by_every_desktop(live):
    base, app, _, cfg = live
    code, r = _post(base + "/api/persona", {"id": "persona:companion"})
    assert (code, r) == (200, {"ok": True})
    assert _state(base)["persona"]["active"] == "persona:companion"
    code, r = _post(base + "/api/desktops/fork", {"name": "Probe", "icon": "star"})
    assert code == 200 and r["ok"], r
    st = _state(base)
    assert st["desktops"]["active"] == r["id"] and st["persona"]["active"] == "persona:companion", st["persona"]
    again = server.App(cfg).build_state()   # a restart reads it back from state/
    assert again["persona"]["active"] == "persona:companion", again["persona"]


@pytest.mark.parametrize("bad", ["persona:nobody", "person:ann-ex", "", None, 3, ["persona:companion"]])
def test_an_unknown_persona_is_refused_and_nothing_changes(live, bad):
    base, *_ = live
    code, r = _post(base + "/api/persona", {"id": bad})
    assert code == 400 and r["ok"] is False and r["error"], (code, r)
    assert _state(base)["persona"]["active"] == "persona:coordinator"


def test_persona_rests_while_the_coordinator_only_waits_for_a_workflow(live, tmp_path):
    """CFG-1752: the Coordinator's record says busy while a Workflow it started runs with its prompt handed back — the transcript's
    turn is over but for the Workflow call and the driver's probe sees the wait on the screen: not working. Mid-turn: working."""
    from aos import turn
    from test_turn import LIB as TURN_LIB, MID_TOOL, WF_OPEN, write_rows
    base, app, status, _ = live
    probe = tmp_path / "probe.sh"
    probe.write_text("#!/usr/bin/env bash\necho workflow\n")
    probe.chmod(probe.stat().st_mode | stat.S_IEXEC)
    tr = write_rows(tmp_path / "coord.jsonl", WF_OPEN)
    app.turn_lib, app.turn_probe = turn.load_lib(str(TURN_LIB)), turn.TurnProbe(str(probe))
    app.transcript_for = lambda pid: tr if pid == 11 else None
    status.write_text("busy")
    app._cache.pop("sessions", None)
    assert _state(base)["persona"]["working"] is False
    write_rows(tmp_path / "coord.jsonl", MID_TOOL)
    app._cache.pop("turn-11", None)
    assert _state(base)["persona"]["working"] is True
