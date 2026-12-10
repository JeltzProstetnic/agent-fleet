"""CFG-1344 in a real headless Chrome, offline. The DEV saw the Coordinator's persona dot for a project in error ("Voice batch
… exited 1") while that project's own tile and its session tab showed plain idle: "but then <that project> should have shown the
error dot as well".
A test server whose live sessions are alpha (idle, its job failed), hushed (confidential, idle, its job failed), kid (a
sub-project of life, idle, its agent failed), life (busy), asky (busy, an open AskUserQuestion), gpuq (idle, in AFD's GPU
queue), rst (busy, its automatic cls running) and the Coordinator (idle). Measured by tests/livedot.check.mjs: each project
tile, the sub-project in life's cloud and each session tab draw the persona dots' state in the persona dots' colours, and
their tooltip says why; the status words and the context stay as they were. The screenshot lands in shots/ (gitignored).
No real session or file of the user's is touched."""
import json
import os
import shutil
import subprocess
import threading
import time

import pytest

import server
from test_dialog_round import write_round
from test_night_server import _exe
from test_pstate import STUB, hook, reply, user, write

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SESSIONS = {"cfg-agent-fleet": (11, "idle"), "alpha": (21, "idle"), "hushed": (41, "idle"), "kid": (51, "idle"), "life": (31, "busy"),
            "asky": (71, "busy"), "gpuq": (61, "idle"), "rst": (81, "busy")}
PARENT = {"kid": "life"}
RED, BLUE, VIOLET = "rgb(229, 83, 75)", "rgb(76, 194, 255)", "rgb(163, 113, 247)"   # the persona dots' error, GPU, restart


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
    (fleet / "setup" / "config" / "fleet-session-confidential.conf").write_text("confidential_root=~/hushed\n")
    rows = "".join(f"| {n} | P1 | {PARENT.get(n, '—')} | `~/{n}` | x | w | code | active | n |\n" for n in SESSIONS)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    for n in SESSIONS:
        (tmp_path / n).mkdir()
    trs = {pid: tmp_path / f"{n}.jsonl" for n, (pid, _) in SESSIONS.items()}
    for n, (pid, _) in SESSIONS.items():
        write(trs[pid], hook("Coordinator"), user("go"), reply("**Coordinator** —on it."))
    write_round(trs[71], ask={"id": "toolu_asky", "questions": [{"question": "Ship it?", "header": "Ship", "multiSelect": False,
                                                                 "options": [{"label": "Yes", "description": "now"}, {"label": "No", "description": "later"}]}]},
                before=[hook("Coordinator"), reply("**Coordinator** —one question.")])
    now = int(time.time())
    (tmp_path / ".afd-autocls.d").mkdir()
    (tmp_path / ".afd-autocls.d" / "81").write_text(f"state=running\nsid=s-81\npct=85\nreason=\nat={now}\nends=\nturn_at=\npostponed=0\nwoken_at={now}\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": next(st for n, (p, st) in SESSIONS.items() if p == pid), "sessionId": f"s-{pid}"}
    app.transcript_for = lambda pid: str(trs[pid]) if pid in trs else None
    app.lease_raw = lambda: {"capacity": 18420, "used": 18420, "free": 0, "unit": "MiB", "server_now": 1_796_341_200_000,
                             "active": [{"project": "life", "job": "talking-head", "amount": 18420, "granted_at": 1_796_340_000_000}],
                             "queue": [{"project": "gpuq", "job": "voice", "amount": 8700, "position": 1}]}
    failed = {"state": "failed", "rc": 1, "started": now - 60, "ended": now - 10}
    app.background = lambda *a: {   # what aos/agents.py keeps of the last 30 min; a confidential session's comes redacted
        "alpha": {"agents": [], "jobs": [{"key": "voice@1", "label": "Voice batch chat-d-001-alpha-z8v", **failed}]},
        "hushed": {"agents": [], "jobs": [{"key": "job-0", "label": None, "detail": None, **failed}]},
        "kid": {"agents": [{"key": "a-1", "label": "Explore", "type": "Explore", **failed}], "jobs": []}}
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path}
    httpd.shutdown()


def test_tiles_sub_tiles_and_tabs_draw_the_persona_dots_state(desk):
    shots = os.environ.get("CFG1344_SHOTS") or os.path.join(os.path.dirname(HERE), "shots")
    os.makedirs(shots, exist_ok=True)
    shot = os.path.join(shots, "cfg1344-livedot.png")
    r = subprocess.run(["node", os.path.join(HERE, "livedot.check.mjs"), desk["base"], shot], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:8000])
    assert out["errors"] == [], out["errors"]
    m = out["measured"]
    tiles, subs, tabs = m["tiles"], m["subs"], m["tabs"]
    # the persona dot says alpha is in error (what the DEV saw) …
    assert "alpha · error · Voice batch chat-d-001-alpha-z8v exited 1" in m["coordinator"], m["coordinator"]
    # … and so do alpha's tile and tab now: the dot red, the why in the tooltip; the status word and the context as before
    p = tiles["alpha"]
    assert p["live"] == ["live-error"] and p["stColor"] == RED and p["st"] == "● idle · 30 %", p
    assert p["title"].startswith("alpha · error — Voice batch chat-d-001-alpha-z8v exited 1\n"), p["title"]
    t = tabs["alpha"]
    assert t["dot"] == "error" and t["dotBg"] == RED and t["title"].startswith("alpha · error — Voice batch chat-d-001-alpha-z8v exited 1"), t
    # a confidential session: the error, never what failed
    s, st = tiles["hushed"], tabs["hushed"]
    assert s["live"] == ["live-error"] and s["title"].startswith("hushed · error — a job failed") and st["dot"] == "error", (s, st)
    assert "Voice" not in s["title"] + st["title"] and st["title"].startswith("hushed · error — a job failed"), (s, st)
    # a sub-project in its parent's cloud: its dot and its colour, its why
    k = subs["kid"]
    assert k["live"] == ["live-error"] and k["dot"] == "error" and k["dotBg"] == RED and k["color"] == RED, k
    assert k["title"].startswith("kid · error — agent Explore failed\n") and "live, idle, 30 %" in k["title"], k["title"]
    assert tabs["kid"]["dot"] == "error", tabs["kid"]
    # the other states the persona dots know: a question (the record still says busy), the GPU queue, the automatic cls
    assert tiles["asky"]["live"] == ["live-waiting"] and tabs["asky"]["dot"] == "waiting", (tiles["asky"], tabs["asky"])
    g = tiles["gpuq"]
    assert g["live"] == ["live-gpu"] and g["stColor"] == BLUE and g["title"].startswith("gpuq · gpu — waiting for the GPU (queue #1, voice)"), g
    assert tabs["gpuq"]["dot"] == "gpu" and tabs["gpuq"]["dotBg"] == BLUE and tabs["gpuq"]["dotAnim"] not in ("", "none"), tabs["gpuq"]
    assert tiles["rst"]["live"] == ["live-restarting"] and tiles["rst"]["stColor"] == VIOLET and tabs["rst"]["dot"] == "restarting", (tiles["rst"], tabs["rst"])
    assert tabs["rst"]["dotBg"] == VIOLET, tabs["rst"]
    # working and idle draw as before, with no why line
    assert tiles["life"]["live"] == ["live-busy"] and tabs["life"]["dot"] == "busy", (tiles["life"], tabs["life"])
    assert tiles["life"]["title"] == "life — size follows use × importance (click for why)", tiles["life"]["title"]
    assert tiles["cfg-agent-fleet"]["live"] == ["live-idle"] and tabs["cfg-agent-fleet"]["dot"] == "idle", tabs["cfg-agent-fleet"]
    assert tabs["life"]["title"].startswith("life · busy · 30 %"), tabs["life"]["title"]
    assert os.path.getsize(shot) > 1000
