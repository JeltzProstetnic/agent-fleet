"""CFG-1333 (UN-118, UN-130) in a real headless Chrome, offline — the DEV 2026-12-06: "in afos <a project> is showing a session
button with 3 long running tasks. <another> does not … also life session is not showing in afos"; Q-1333-TABS "Live sessions + running jobs". A test
server whose fleet has: the Coordinator; life, a fresh live session nobody opened a tab for; pilot, live with a running tmux job;
lab, no session but a running job (the Z8 queue); secret, a live session of the confidential family with a job (shown like
any other since CFG-1339); quiet, nothing going.
Measured by tests/autotabs.check.mjs on the DEV's layout (columns) and the mosaic: a tab for life, pilot, lab and secret by
themselves, none for quiet, the Coordinator's tab still the active one; the automatic tabs are not written into the desktop's
tab list; closing lab's hides it, a reload keeps it hidden, a new job key brings it back; life's × asks before ending the live
session (CFG-1451) and No keeps the tab; the tab an ended session leaves (hideTab) stays hidden until a
new session id; a hand-opened tab of a quiet project closes as today; clicking an automatic tab adopts it as a hand tab. The
screenshots land in shots/ (gitignored) or $CFG1333_SHOTS. No real session or file of the user's is touched."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server
from test_night_server import _exe
from test_pstate import STUB, hook, reply, user, write

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SESSIONS = {"cfg-agent-fleet": (11, "idle"), "life": (31, "busy"), "pilot": (21, "busy"), "secret": (41, "busy")}
PROJECTS = ("cfg-agent-fleet", "life", "pilot", "secret", "lab", "quiet")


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
    (fleet / "setup" / "config" / "fleet-session-confidential.conf").write_text("confidential_root=~/secret\n")
    rows = "".join(f"| {n} | P1 | — | `~/{n}` | x | w | code | active | n |\n" for n in PROJECTS)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    for n in PROJECTS:
        (tmp_path / n).mkdir()
    trs = {pid: tmp_path / f"{n}.jsonl" for n, (pid, _) in SESSIONS.items()}
    for n, (pid, _) in SESSIONS.items():
        write(trs[pid], hook("Coordinator"), user("go"), reply("**Coordinator** — on it."))
    now = int(__import__("time").time())
    (tmp_path / ".claude").mkdir()
    (tmp_path / ".claude" / ".gpi-state.json").write_text(json.dumps({"ops": {
        "voice": {"label": "Voice batch pilot", "pct": 5, "detail": "IndexTTS-2", "tmux_session": "voice", "started": now - 50},
        "lane": {"label": "lab z8 queue", "pct": 70, "tmux_session": "lane", "started": now - 70},
        "hush": {"label": "secret merger export", "pct": 10, "tmux_session": "hush", "started": now - 30}}}))
    table = {"voice": {"project": "pilot", "path": str(tmp_path / "pilot")}, "lane": {"project": None, "path": str(tmp_path / "lab")},
             "hush": {"project": "secret", "path": str(tmp_path / "secret")}}
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": next(st for n, (p, st) in SESSIONS.items() if p == pid), "sessionId": f"s-{pid}"}
    app.transcript_for = lambda pid: str(trs[pid]) if pid in trs else None
    monkeypatch.setattr(app, "tmux_live", lambda: set(table))
    monkeypatch.setattr(app, "tmux_projects", lambda: table)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "now": now}
    httpd.shutdown()


@pytest.mark.parametrize("layout", ["columns", "mosaic"])   # the DEV's desk is columns; a bug once passed on the mosaic only
def test_live_sessions_and_running_jobs_get_their_tabs_by_themselves(desk, layout):
    shots = os.environ.get("CFG1333_SHOTS") or os.path.join(os.path.dirname(HERE), "shots")
    os.makedirs(shots, exist_ok=True)
    shot = os.path.join(shots, f"cfg1333-{layout}.png")
    r = subprocess.run(["node", os.path.join(HERE, "autotabs.check.mjs"), desk["base"], layout, shot], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:8000])
    assert out["errors"] == [], out["errors"]
    assert out["layout"] == layout
    lane = f"lane@{desk['now'] - 70}"
    # the tabs appear by themselves — a live session (life), a running job without a session (lab), both (pilot), a
    # session of the confidential family (secret — a full tab since CFG-1339) — none for quiet; the Coordinator stays the active tab (no stolen focus)
    f = out["first"]
    assert f["tabs"] == ["cfg-agent-fleet", "lab", "life", "pilot", "secret"], f["tabs"]
    assert f["activeTab"] == "cfg-agent-fleet" and f["onTab"] == "cfg-agent-fleet", f
    assert f["auto"] == ["lab", "life", "pilot", "secret"], "every one of them is marked as having come by itself"
    assert f["handTabs"] == [], "the automatic tabs are not written into the desktop's tab list"
    assert "1 job running" in f["titles"]["lab"] and "a live session" in f["titles"]["life"] and "a live session, 1 job running" in f["titles"]["pilot"], f["titles"]
    assert f["dots"]["life"] == "busy" and f["dots"]["lab"] == "off", f["dots"]
    # CFG-1392 (the DEV 2026-12-09: "the background jobs with their spinners dont need to be shown in the tab button at all … the
    # tab being there tells me sth is happening in it"): the tabs still come for the jobs, their buttons carry no count
    assert all(v is None for v in f["bgBadges"].values()) and {"lab", "pilot"} <= set(f["bgBadges"]), f["bgBadges"]
    assert f["secretConfidential"] is False, "CFG-1339: the family is shown on his own screen like any other project"
    # closing lab's tab: gone, remembered with the job that ran; the page reloaded keeps it hidden
    c = out["closedCru"]
    assert "lab" not in c["tabs"] and c["closed"] == {"lab": {"sid": None, "jobs": [lane]}}, c
    assert "lab" not in out["reloaded"]["tabs"] and out["reloaded"]["activeTab"] == "cfg-agent-fleet", out["reloaded"]
    # a job key not seen when it was closed: the tab is back, the memory spent; the active tab untouched
    b = out["newJob"]
    assert "lab" in b["tabs"] and b["auto"] == ["lab", "life", "pilot", "secret"] and b["closed"] == {} and b["activeTab"] == "cfg-agent-fleet", b
    # life's × asks first — a live session is ENDED, never only hidden (CFG-1451); No keeps the tab; the tab an ended session leaves
    # (hideTab, as tabGone runs it) is hidden for this session (pid + session id); a new session id brings it back
    assert out["lifeAsked"] == "Do you want to end this session?", out["lifeAsked"]
    assert "life" in out["lifeNo"]["tabs"] and out["lifeNo"]["closed"] == {}, out["lifeNo"]
    l = out["closedLife"]
    assert "life" not in l["tabs"] and l["closed"] == {"life": {"sid": "31:s-31", "jobs": []}}, l
    assert "life" not in out["sameSession"]["tabs"], "the same session, a poll later: still closed"
    assert "life" in out["newSession"]["tabs"] and out["newSession"]["closed"] == {}, out["newSession"]
    # a hand-opened tab of a quiet project behaves as today: opened by a click (right after the Coordinator, before the automatic
    # ones), closed for good, nothing remembered
    q = out["quiet"]
    assert q["opened"]["tabs"][:2] == ["cfg-agent-fleet", "quiet"] and q["opened"]["activeTab"] == "quiet" and q["opened"]["handTabs"] == ["quiet"], q["opened"]
    assert "quiet" not in q["opened"]["auto"], q["opened"]["auto"]
    assert "quiet" not in q["closed"]["tabs"] and q["closed"]["closed"] == {} and q["closed"]["handTabs"] == [], q["closed"]
    # clicking an automatic tab adopts it: a hand tab from then on, and the active one
    a = out["adopted"]
    assert a["activeTab"] == "pilot" and a["handTabs"] == ["pilot"] and "pilot" not in a["auto"], a
    assert os.path.getsize(shot) > 1000
