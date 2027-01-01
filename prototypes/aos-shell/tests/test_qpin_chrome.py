"""CFG-1329 (UN-130) in a real headless Chrome, offline: two sessions wait at an AskUserQuestion (asked at different times),
the Coordinator and alpha do not. Measured by tests/qpin.check.mjs on the DEV's layout (columns) and the mosaic: the oldest question
pinned above the input box in the Coordinator's tab, titled with its project in the project's colour, '1 of 2' and the other
project to switch to; no "?" on the Coordinator; the switch; the draft following into the asking session's own tab where the
card is in the log and not pinned twice; answering from the pinned card posts what the own-tab card posts; once the server
stops listing the question the block moves on and the tile's "?" goes. No real session or file of the user's is touched."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server
from test_night_server import _exe
from test_pstate import STUB, hook, reply, user, write
from test_pstate_chrome import ask_round

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SESSIONS = {"cfg-agent-fleet": (11, "idle"), "waity": (14, "busy"), "waity2": (15, "busy"), "alpha": (21, "busy")}


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", STUB)
    (tmp_path / "list.txt").write_text("".join(f"{n}: {st}, pid {pid}, context 30 %\n" for n, (pid, st) in SESSIONS.items()))
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    rows = "".join(f"| {n} | P1 | — | `~/{n}` | x | w | code | active | n |\n" for n in SESSIONS)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    for n in SESSIONS:
        (tmp_path / n).mkdir()
    trs = {pid: tmp_path / f"{n}.jsonl" for n, (pid, _) in SESSIONS.items()}
    for n, (pid, _) in SESSIONS.items():
        write(trs[pid], hook("Coordinator"), user("go"), reply("**Coordinator** — on it."))
    ask_round(trs[14], "toolu_waity", "2026-12-04T21:00:00.000Z", hold=True)   # CFG-1503: held by its hook — the answerable card
    ask_round(trs[15], "toolu_waity2", "2026-12-04T20:00:00.000Z", hold=True)   # waited on longest
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": next(st for n, (p, st) in SESSIONS.items() if p == pid), "sessionId": f"s-{pid}"}
    app.transcript_for = lambda pid: str(trs[pid]) if pid in trs else None
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "app": app, "httpd": httpd}   # app: a test's fakes (test_opens_chrome.py); httpd: its listeners (test_docopen_chrome.py)
    httpd.shutdown()


@pytest.mark.parametrize("layout", ["columns", "mosaic"])   # the DEV's desk is columns; a bug once passed on the mosaic only
def test_another_sessions_question_is_pinned_in_every_tab(desk, layout):
    shots = os.environ.get("AOS_SHOTS_DIR") or os.path.join(os.path.dirname(HERE), "shots")
    os.makedirs(shots, exist_ok=True)
    shot = os.path.join(shots, f"1329-pinned-{layout}.png")
    r = subprocess.run(["node", os.path.join(HERE, "qpin.check.mjs"), desk["base"], layout, shot], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:8000])
    assert out["errors"] == [], out["errors"]
    assert out["layout"] == layout and out["activeTab"] == "cfg-agent-fleet"
    # Q-1329-PLACE: in the Coordinator's tab, the oldest question of another session, above the input box at the bottom right,
    # titled '<project> asks' in the project's colour (not the accent); the log ends above it
    f = out["first"]
    assert f["shown"] and f["title"] == "waity2 asks" and f["qid"] == "toolu_waity2" and f["kind"] == "ask", f
    assert f["block"]["bottom"] <= f["bar"]["top"] + 1, f"the block is not above the input box: {f['block']} vs {f['bar']}"
    assert abs(f["block"]["right"] - f["chat"]["right"]) <= 6 and f["block"]["left"] > f["chat"]["left"], f"not at the right: {f['block']} in {f['chat']}"
    assert f["log"]["bottom"] <= f["block"]["top"] + 1, f"the chat does not scroll above it: log {f['log']} block {f['block']}"
    assert f["titleColour"].startswith("rgb") and f["titleColour"] != "rgb(242, 184, 75)", f["titleColour"]
    assert f["cardHeadShown"] is False, "the card's own head would repeat the title"
    assert f["buttons"] == ["Decline", "Chat about this"], "Q-1322-DECLINE: both ways out in the pinned card too"
    # Q-1329-MANY: '1 of N' and the other waiting project's name in a small row; the switch shows its round
    assert f["count"] == "1 of 2" and f["others"] == ["waity"], f
    s = out["switched"]
    assert s["title"] == "waity asks" and s["count"] == "2 of 2" and s["others"] == ["waity2"] and s["qid"] == "toolu_waity", s
    # the ? (Q-1283-SIGNAL) and the card come from one source: the waiting tiles carry it, the Coordinator's does not
    assert out["coordBadge"] is False and out["tileBadges"] == [True, True, False], (out["coordBadge"], out["tileBadges"])
    # in the asking session's own tab its card stays in the log as today, with the draft typed into the pinned card; no pinned duplicate
    o = out["ownTab"]
    assert o["activeTab"] == "waity" and o["logCards"] == 1 and o["logQid"] == "toolu_waity" and o["logText"] == "from the Coordinator tab", o
    assert o["logHeadShown"] is True and o["pinnedWaity"] is False and o["pinTitle"] == "waity2 asks" and o["pinCount"] == "" and o["pinQid"] == "toolu_waity2", o
    # back in the Coordinator's tab the pick and the text are still there
    b = out["back"]
    assert b["title"] == "waity asks" and b["text"] == "from the Coordinator tab", b
    # answering there: the own-tab card's answer path (one POST with the round's id); the block moves to the next question at
    # once, and once the server stops listing the answered one waity's ? is gone too
    assert out["sentState"] == {"qid": "toolu_waity2", "title": "waity2 asks", "toast": "Answers sent"}, out["sentState"]
    assert len(out["posted"]) == 2 and out["posted"][0]["id"] == "toolu_waity" and out["posted"][0]["answers"][0]["text"] == "from the Coordinator tab", out["posted"]
    a = out["afterAnswer"]
    assert a["title"] == "waity2 asks" and a["count"] == "" and a["others"] == [] and a["waityTileBadge"] is False, a
    # CFG-1322 (the DEV: "answers should be shown in summary in the chat after answering"): the Coordinator's chat shows what went to
    # waity from here, once, titled with the project — the text won over the pick on a single-select, as the console does
    assert out["notesAfterAnswer"] == [{"outcome": "answered", "qid": "toolu_waity", "title": "waity — answered", "lines": [["Ship", "from the Coordinator tab"]]}], out["notesAfterAnswer"]
    # Decline on the pinned waity2 card: {decline} posted, the note says declined, the block goes once the server stops listing it
    assert out["posted"][-1] == {"project": "waity2", "id": "toolu_waity2", "decline": True}, out["posted"]
    assert out["declinedState"]["toast"] == "Declined", out["declinedState"]   # the card itself may already have moved on (pinAnswered)
    assert out["notesAfterDecline"][-1] == {"outcome": "declined", "qid": "toolu_waity2", "title": "waity2 — declined", "lines": [["Ship", "declined"]]}, out["notesAfterDecline"]
    assert len(out["notesAfterDecline"]) == 2 and out["pinGone"] is True
    assert os.path.getsize(shot) > 1000
