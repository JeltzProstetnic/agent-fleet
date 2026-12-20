"""CFG-1623 in a real headless Chrome, offline: a chat widget's tab of a project with no live session (the owner 2026-12-20: "i
still cant start sesions in afos"; "there used to be buttons on the mepty widgets that allowed me to click on them, they are
gone"). Measured by tests/panestart.check.mjs on a fake fleet runner (no real session): the widget's log offers the main chat's
start row (Start it, on the Z8 model), the click posts /api/session/dormant/start and the fake runner gets the start, and the
project's tile in the Projects widget shows that same tab with the row."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server
from test_night_server import _exe
from test_pstate import hook, reply, user, write

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SESSIONS = {"cfg-agent-fleet": (11, "idle"), "alpha": (21, "busy")}
STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  start) echo "started $2" ;;
  *) exit 2 ;;
esac
"""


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
    names = [*SESSIONS, "dormant"]
    rows = "".join(f"| {n} | P1 | — | `~/{n}` | x | w | code | active | n |\n" for n in names)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    for n in names:
        (tmp_path / n).mkdir()
    trs = {pid: tmp_path / f"{n}.jsonl" for n, (pid, _) in SESSIONS.items()}
    for n, (pid, _) in SESSIONS.items():
        write(trs[pid], hook("Coordinator"), user("go"), reply("**Coordinator** — on it."))
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": next(st for n, (p, st) in SESSIONS.items() if p == pid), "sessionId": f"s-{pid}"}
    app.transcript_for = lambda pid: str(trs[pid]) if pid in trs else None
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path}
    httpd.shutdown()


def test_a_chat_widget_tab_of_a_project_with_no_session_offers_start_it(desk):
    shots = os.environ.get("AOS_SHOTS_DIR") or os.path.join(os.path.dirname(HERE), "shots")
    os.makedirs(shots, exist_ok=True)
    r = subprocess.run(["node", os.path.join(HERE, "panestart.check.mjs"), desk["base"], os.path.join(shots, "cfg1623-widget-start.png")],
                       capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    o = out["opened"]
    assert o and o["on"] == "dormant" and o["logTab"] == "dormant", o
    assert "dormant has no live session" in (o["log"] or ""), o
    assert "Start it" in o["buttons"] and "on the Z8 model (local)" in o["buttons"], o
    assert out["hasButton"] is True
    assert out["starts"] and out["starts"][0]["url"] == "/api/session/dormant/start", out["starts"]
    log = (desk["tmp"] / "calls.log").read_text()
    assert "start\x1fdormant\x1f--ordered\x1fstart dormant (clicked in aos-shell)" in log, "the fake runner never got the start"
    assert "Starting dormant" in out["toast"], out["toast"]
    # the tile in the Projects widget shows the widget's tab of it, with the same row — never a blank area
    assert out["away"]["on"] == "alpha", out["away"]
    assert out["tileFound"] is True
    t = out["tile"]
    assert t["on"] == "dormant" and "Start it" in t["buttons"], t
