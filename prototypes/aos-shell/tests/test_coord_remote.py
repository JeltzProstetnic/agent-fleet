"""The Home tab on another machine's Coordinator: machines.json's "coordinator" names the machine whose coordinator session the
Home tab IS (AFOS on the Z8, the owner's coordinator session on WSL). The page gets the key "<project>@<machine>" as its
coordinator, so the separate automatic tab of that session never appears twice, and a line typed on Home, an end, the view
and the question cards all go over the hop as the existing "<project>@<machine>" tab does. Absent or naming an unknown
machine: this machine's coordinator, exactly as before. The fake runner stands for `ssh … afos-remote.sh`; no ssh."""
import json
import stat
import threading
import time
import urllib.error
import urllib.request

import pytest

import server
from aos.machines import load_config
from test_dialog_round import FS_STUB
from test_machines import CONFIG, Fake, ran

# the Z8 here is the OTHER machine: AFOS runs on "wsl" in CONFIG, so the coordinator session lives on "z8" in these tests
COORD = {"project": "cfg-agent-fleet", "pid": 505, "sid": "505:s-505", "status": "idle", "context": 12, "question": False,
         "asked_at": None, "persona": None, "idle_s": 5, "confidential": False, "drivable": True, "dialog": None,
         "statusline": None, "ctx": None, "size": 3}
SNAP = {"v": 1, "machine": "z8", "label": "Z8", "host": "z8", "rev": "abc", "at": 1000.0, "errors": [], "sessions": [COORD]}
PROJECTS = ("cfg-agent-fleet", "lab")


def _view_answer(payload):
    return ran(out=json.dumps({"project": payload["project"], "pid": payload.get("pid"), "kind": payload["kind"], "confidential": False,
                               "size": 9, "messages": [{"role": "assistant", "text": f"hello from {payload['project']} there"}]}))


def _shell(tmp_path, monkeypatch, config):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE", "AFD_URL", "AFD_TOKEN"):
        monkeypatch.delenv(k, raising=False)
    script = tmp_path / "fs.sh"
    script.write_text(FS_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("STUB", str(tmp_path))
    (tmp_path / "list.txt").write_text("lab: idle, pid 12, context 20 %\n")   # no coordinator session on this machine
    fleet = tmp_path / "cfg-agent-fleet"
    for d in ("cross-project", "setup/config"):
        (fleet / d).mkdir(parents=True)
    rows = "".join(f"| {n} | P1 | — | `~/{n}` | x | w | code | active | n |\n" for n in PROJECTS)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    (tmp_path / "lab").mkdir()
    (tmp_path / "machines.json").write_text(json.dumps(config))
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(script), remote_session=str(script), machines_file=str(tmp_path / "machines.json"))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    fake = Fake({("z8", "snapshot"): ran(out=json.dumps(SNAP)), ("z8", "view"): _view_answer,
                 ("z8", "send"): ran(out="ok\n"), ("z8", "stop"): ran(out="stopped\n")})
    app.machines.run = fake
    monkeypatch.setattr(app, "_background", lambda key, ttl, fn: fn())
    monkeypatch.setattr(app, "transcript_for", lambda pid: None)
    monkeypatch.setattr(app, "session_record", lambda pid: None, raising=False)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "app": app, "fake": fake, "httpd": httpd}


@pytest.fixture
def home_there(tmp_path, monkeypatch):
    s = _shell(tmp_path, monkeypatch, dict(CONFIG, coordinator="z8"))
    yield s
    s["httpd"].shutdown()


@pytest.fixture
def home_here(tmp_path, monkeypatch):
    s = _shell(tmp_path, monkeypatch, CONFIG)
    yield s
    s["httpd"].shutdown()


def _get(url):
    try:
        with urllib.request.urlopen(url, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def _local(s):
    p = s["tmp"] / "calls.log"
    return [l.rstrip("\x1f").split("\x1f") for l in p.read_text().splitlines()] if p.exists() else []


def test_the_config_keeps_a_known_coordinator_machine_and_drops_an_unknown_one(tmp_path):
    p = tmp_path / "machines.json"
    p.write_text(json.dumps(dict(CONFIG, coordinator="z8")))
    assert load_config(str(p))["coordinator"] == "z8"
    p.write_text(json.dumps(dict(CONFIG, coordinator="mars")))
    c = load_config(str(p))
    assert c is not None and "coordinator" not in c, "an unknown machine: dropped, the coordinator stays on this machine"
    p.write_text(json.dumps(dict(CONFIG, coordinator=7)))
    assert "coordinator" not in load_config(str(p))
    p.write_text(json.dumps(CONFIG))
    assert "coordinator" not in load_config(str(p)), "absent: as before"


def test_the_page_gets_the_other_machines_coordinator_key_as_home(home_there):
    app = home_there["app"]
    assert app.coord_key == "cfg-agent-fleet@z8"
    code, st = _get(home_there["base"] + "/api/state")
    assert code == 200 and st["coordinator"] == "cfg-agent-fleet@z8", st.get("coordinator")
    assert st["brain"]["live"] is True, "the coordinator session over there is live"
    code, fs = _get(home_there["base"] + "/api/fleet-state")
    assert fs["coordinator"] == "cfg-agent-fleet@z8"
    assert fs["sessions"]["cfg-agent-fleet@z8"]["live"], "the session is listed under the very key Home has — the page never draws it twice"


def test_a_line_typed_on_home_goes_over_the_hop_to_the_coordinator_there(home_there):
    code, r = _post(home_there["base"] + "/api/chat", {"text": "hello  there"})
    assert code == 200 and r.get("pending") is True and r.get("sent") == "hello there", r
    sends = [c for c in home_there["fake"].calls if c[1] == "send"]
    assert sends == [("z8", "send", {"project": "cfg-agent-fleet", "text": "hello there", "ordered": "hello there"})], sends
    assert not any(c[0] == "send" for c in _local(home_there)), "nothing typed into this machine's (absent) coordinator"
    code, r = _get(home_there["base"] + "/api/chat/reply")
    assert r == {"done": True}, "the answer arrives in the Home tab's view, read over the hop"


def test_homes_view_and_end_route_by_its_key(home_there):
    code, v = _get(home_there["base"] + "/api/session/cfg-agent-fleet%40z8")
    assert code == 200 and v["machine"] == "z8" and v["messages"][0]["text"] == "hello from cfg-agent-fleet there"
    code, r = _post(home_there["base"] + "/api/session/cfg-agent-fleet%40z8/end", {"op": "end"})
    assert code == 200 and r["ok"] is True, r
    for _ in range(100):
        if any(c[1] == "stop" for c in home_there["fake"].calls):
            break
        time.sleep(0.05)
    assert [c[2]["project"] for c in home_there["fake"].calls if c[1] == "stop"] == ["cfg-agent-fleet"]


def test_a_refused_home_line_says_so_with_the_others_machine(home_there):
    home_there["fake"].answers[("z8", "send")] = ran(3, "", "fleet-session: refused: pid 505 shows a dialog (ask)")
    code, r = _post(home_there["base"] + "/api/chat", {"text": "x"})
    assert code == 200 and not r.get("pending") and r.get("waiting") is True, r


def test_without_the_key_home_is_this_machines_coordinator_as_before(home_here):
    app = home_here["app"]
    assert app.coord_key == "cfg-agent-fleet"
    code, st = _get(home_here["base"] + "/api/state")
    assert st["coordinator"] == "cfg-agent-fleet"
    from test_mailbox_server import outbox_texts
    (home_here["tmp"] / "list.txt").write_text("lab: idle, pid 12, context 20 %\ncfg-agent-fleet: busy, pid 11, context 40 %\n")   # a Coordinator here
    app.session_record = lambda pid: {"status": "busy", "sessionId": "coord"} if pid == 11 else None
    app._cache.pop("sessions", None)
    code, r = _post(home_here["base"] + "/api/chat", {"text": "local"})
    assert not [c for c in home_here["fake"].calls if c[1] == "send"], "nothing over the hop"
    assert r["why"] == "queued" and outbox_texts(home_here["tmp"], "coord") == ["local"], (r, "the line is in this machine's Coordinator's outbox (CFG-1705)")
    assert not any(c[0] == "send" for c in _local(home_here)), "nothing typed locally either"
