"""CFG-1381 in a real headless Chrome, offline. The DEV 2026-12-08 verbatim: "projects with active subproject sessions are not
visible enough, i want the same golden border around the parent project but dashed line or some alternative." A test server
whose live sessions are the Coordinator, hushed (registry Parent: work), life (busy) and kid (Parent: life). Measured by
tests/sublive.check.mjs in Columns (the DEV's desk) and the mosaic: work's tile — no session of its own — draws a dashed border
in the golden colour of a working live tile's solid one (life's), inside the tile where the solid one sits; life, live itself,
keeps its solid border and no dashed one; eMotion (its sub-project idle) draws neither; a redraw keeps the marks. The
screenshot of the Projects widget lands in $CFG1381_SHOTS (default /tmp/claude-1000). No real session or file is touched."""
import json
import os
import re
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
SHOTS = os.environ.get("CFG1381_SHOTS", "/tmp/claude-1000")
LIVE = {"cfg-agent-fleet": (11, "idle"), "hushed": (21, "busy"), "life": (31, "busy"), "kid": (41, "idle")}
PARENT = {"hushed": "work", "pdp": "work", "kid": "life", "eMotion.implementation": "eMotion"}
PROJECTS = ["cfg-agent-fleet", "work", "hushed", "pdp", "life", "kid", "eMotion", "eMotion.implementation"]


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", STUB)
    (tmp_path / "list.txt").write_text("".join(f"{n}: {st}, pid {pid}, context 30 %\n" for n, (pid, st) in LIVE.items()))
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    rows = "".join(f"| {n} | P1 | {PARENT.get(n, '—')} | `~/{n}` | x | w | code | active | n |\n" for n in PROJECTS)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    for n in PROJECTS:
        (tmp_path / n).mkdir()
    trs = {pid: tmp_path / f"{n}.jsonl" for n, (pid, _) in LIVE.items()}
    for n, (pid, _) in LIVE.items():
        write(trs[pid], hook("Coordinator"), user("go"), reply("**Coordinator** — on it."))
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": next(st for n, (p, st) in LIVE.items() if p == pid), "sessionId": f"s-{pid}"}
    app.transcript_for = lambda pid: str(trs[pid]) if pid in trs else None
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path}
    httpd.shutdown()


def _rgb(css):
    """The first colour in a computed value, as (r, g, b, a)."""
    m = re.search(r"rgba?\(([\d.]+), ([\d.]+), ([\d.]+)(?:, ([\d.]+))?\)", css or "")
    return m and (int(float(m[1])), int(float(m[2])), int(float(m[3])), round(float(m[4] or 1), 2))


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_a_parent_of_a_live_sub_project_draws_a_dashed_golden_border(desk, layout):
    os.makedirs(SHOTS, exist_ok=True)
    shot = os.path.join(SHOTS, f"cfg1381-sub-live-{layout}.png")
    r = subprocess.run(["node", os.path.join(HERE, "sublive.check.mjs"), desk["base"], layout, shot], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    assert out["errors"] == [], out["errors"]
    for when in ("first", "redrawn"):
        m = out[when]
        assert m["layout"] == layout, m["layout"]
        t = m["tiles"]
        assert set(t) == {"cfg-agent-fleet", "work", "life", "eMotion"}, sorted(t)   # the sub-projects sit in their parent's cloud
        iv, life, aiw = t["work"], t["life"], t["eMotion"]
        golden = _rgb(life["shadow"])   # a working live tile's solid border: #f2b84b88
        print(when, "life's solid border:", golden, "| work's dashed one:", iv["before"])
        assert golden and golden[:3] == (242, 184, 75), life["shadow"]
        # work: no session of its own, hushed runs — dashed, the same golden, where the solid border sits
        assert iv["subLive"] and not iv["isLive"] and iv["shadow"] == "none", iv
        b = iv["before"]
        assert b and b["style"] == "dashed" and _rgb(b["color"]) == golden and b["width"] >= 1.5, b
        assert b["inset"] == ["0px", "0px", "0px", "0px"] and b["events"] == "none" and b["radius"] != "0px", b
        # life: live itself — its solid border, no dashed one, although kid runs too
        assert life["isLive"] and not life["subLive"] and life["before"] is None, life
        # eMotion: its sub-project has no session — nothing; nor the Coordinator, live without live sub-projects
        assert not aiw["subLive"] and aiw["before"] is None and aiw["shadow"] == "none", aiw
        assert not t["cfg-agent-fleet"]["subLive"] and t["cfg-agent-fleet"]["isLive"], t["cfg-agent-fleet"]
    assert os.path.getsize(shot) > 3000, shot
