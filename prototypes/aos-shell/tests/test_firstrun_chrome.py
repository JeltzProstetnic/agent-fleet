"""CFG-1327 S2 (UN-091 — the DEV: "he starts with only the chat and the technical parts of the agent fleet onboarding, if this
hasnt been done already. including the dont panic text art in ANY case") in a real headless Chrome, offline: a fresh install
(no state/onboarded, the fleet's .setup-pending there, the Coordinator not running, a stub fleet-session.sh). Measured by
tests/firstrun.check.mjs: the chat alone with the first run's card above it and the DON'T PANIC art, no taskbar, no other
widget, none of the old onboarding cards; "Start the Coordinator" → fleet-session.sh start <config project> → the technical
part in the chat (the Coordinator's own question in the log); the fleet's marker gone → "what may I read" with the sources on
this machine only; the desk proposal with the priorities → the full desk with the unticked widget hidden; a reload stays on
the desk. And on a phone: the same card above the chat, inside the screen. No real session or file of the user's is touched."""
import json
import os
import shutil
import stat
import subprocess
import threading

import pytest

import server
from test_firstrun import AFLEET, STUB
from test_pstate import hook, reply, user, write

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


@pytest.fixture
def fresh(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = tmp_path / "fs.sh"
    fs.write_text(STUB)
    fs.chmod(fs.stat().st_mode | stat.S_IEXEC)
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation", "setup/scripts"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile\n\n## Identity\n- **Name:** (Your Name)\n")
    (fleet / "setup" / "scripts" / "afleet.sh").write_text(AFLEET)
    (fleet / ".setup-pending").write_text("")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| fleet-home | P1 | — | `~/fleet-home` | x | w | config | active | n |\n"
        "| notes | P2 | — | `~/notes` | x | w | writing | active | n |\n")
    (tmp_path / "fleet-home").mkdir()
    (tmp_path / "notes" / "docs").mkdir(parents=True)
    (tmp_path / "notes" / "docs" / "pending-chapter.md").write_text(
        "<!-- Action: act -->\n<!-- Work: stage=draft; status=open; next=Write chapter two -->\n# Chapter two\n")
    tr = tmp_path / "coordinator.jsonl"
    write(tr, hook("Coordinator"), user("Starting Agent Fleet."), reply("**Coordinator** — Everything is set up. What's your name?"))
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        coordinator="fleet-home", fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "idle", "sessionId": f"s-{pid}"}
    app.transcript_for = lambda pid: str(tr) if pid == 4242 else None
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "fleet": fleet, "state": tmp_path / "state", "tmp": tmp_path}
    httpd.shutdown()


def _run(fresh, scenario, shots=""):
    args = ["node", os.path.join(HERE, "firstrun.check.mjs"), fresh["base"], str(fresh["fleet"]), scenario] + ([shots] if shots else [])
    r = subprocess.run(args, capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:9000])
    assert out["errors"] == [], out["errors"]
    return out


def test_the_first_run_walks_from_the_chat_alone_to_the_full_desk(fresh):
    shots = os.environ.get("AOS_SHOTS_DIR") or "/tmp/claude-1000"
    os.makedirs(shots, exist_ok=True)
    out = _run(fresh, "walk", shots)
    f = out["first"]
    # UN-091: the chat only — no other widget, no side column, no taskbar, none of the old cards over the desk
    assert f["htmlClass"] is True and f["areas"] == ["chat"], f
    assert f["cols"] == {"left": False, "center": True, "right": False} and f["mosaicShown"] is False, f
    assert f["taskbar"] == "none" and f["overlay"] is False, f
    # the DON'T PANIC art in ANY case, afleet.sh's own (the fixture's art), above the chat and inside the window
    assert f["art"] == " ART LINE ONE\n ART LINE TWO\n\n Starting Agent Fleet." and f["artShown"], f
    assert f["card"]["b"] <= f["chat"]["t"] + 1 and f["docOverflowX"] <= 0, (f["card"], f["chat"])
    assert f["step"] == "coordinator" and f["buttons"] == ["Start the Coordinator", "Continue without it"], f
    assert f["dots"] == ["now", "next", "next", "next"] and f["chatInput"] is True, f
    # Start the Coordinator: fleet-session.sh start <config project>, then the technical part in its chat
    t = out["technical"]
    assert out["firstrunPosts"][0] == {"op": "start"}, out["firstrunPosts"]
    assert "start fleet-home" in (fresh["tmp"] / "calls.txt").read_text()
    assert t["step"] == "technical" and "below" in t["lead"] and t["buttons"] == ["Skip for now"], t
    assert "What's your name?" in t["log"] and t["areas"] == ["chat"] and t["art"], t
    # the Coordinator's refinement deleted .setup-pending: what may I read — the profile only (no contacts, no catalog here)
    r = out["read"]
    assert r["step"] == "read" and r["sources"] == ["profile"] and r["buttons"] == ["Next: your desk"], r
    assert r["afterAllow"] == {"profile": "granted"}, r
    # the desk proposal: five widgets, all ticked; the priorities: the open item of the notes project; the advice
    d = out["desk"]
    assert d["step"] == "desk" and d["widgets"] == ["projects", "next", "people", "topics", "entertainment"], d
    assert d["ticked"] == d["widgets"] and any("Write chapter two" in x for x in d["priorities"]), d
    assert "little by little" in d["advice"] and d["buttons"] == ["Start: the full desk"], d
    assert out["tickedAfterAnswer"] == ["projects", "next", "people", "topics"], "a priority answered keeps what was unticked"
    assert out["firstrunPosts"][-1] == {"op": "desk", "hide": ["entertainment"]}, out["firstrunPosts"]
    # the full desk: the widgets, the taskbar, no card, no art, no old cards; Entertainment hidden as unticked
    a = out["after"]
    assert a["htmlClass"] is False and a["card"] is False and a["overlay"] is False and a["taskbar"] == "flex", a
    assert {"chat", "projects", "people", "next", "topics"} <= set(a["areas"]) and "entertainment" not in a["areas"], a
    assert (fresh["state"] / "onboarded").exists()
    assert out["reloaded"]["card"] is False and "projects" in out["reloaded"]["areas"], out["reloaded"]
    for n in ("coordinator", "read", "desk", "after"):
        assert os.path.getsize(os.path.join(shots, f"cfg1327-s2-firstrun-{n}.png")) > 1000


def test_the_first_run_on_a_phone(fresh):
    out = _run(fresh, "phone")
    f = out["first"]
    assert f["phone"] is True and f["areas"] == ["chat"] and f["step"] == "coordinator" and f["artShown"], f
    assert f["docOverflowX"] <= 0 and f["card"]["r"] <= 412 and f["card"]["b"] <= f["chat"]["t"] + 1, f
