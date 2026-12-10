"""CFG-1407 and CFG-1405 in a real headless Chrome, offline (tests/homequeue.check.mjs). A test server with the Coordinator
(cfg-agent-fleet) and one session, waity, whose transcript carries his lines (tests/test_console_chrome.py's log).
CFG-1407 (the DEV 2026-12-09: the Coordinator's tab "should be titled HOME in that case", then "not in capitals though"; Q-HOME-TOPBAR
"'House'"): the Coordinator's tab reads "Home" and stays without ×; the top bar's smart-home item reads "House" — its label, its
tooltip, its placeholder dots' tooltip, its panel's heading — so "Home" means the Coordinator's tab alone.
CFG-1405 (the DEV 2026-12-09: "the queued messages should appear in same color (incl background) as user text in console when in
console mode." + "and should be same color and size in chat mode as the input box itself"): a line in the send queue has the
input box's text colour and size in chat mode, and his console line's colour and background in console mode — his own console
colours included, and it follows when he changes them. Screenshots go to CFG1407_SHOTS (default: the test's tmp dir)."""
import json
import os
import subprocess
import threading

import pytest

import server
from test_console_chrome import write_console_log
from test_dialog_round import FS_STUB
from test_night_server import _exe
from test_qcard_chrome import CHROME, HERE

pytestmark = pytest.mark.skipif(not os.path.exists(CHROME), reason="full Chrome needed")


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", FS_STUB)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\nwaity: busy, pid 14, context 30 %\n")
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| waity | P1 | — | `~/w` | x | w | code | active | n |\n")
    for d in ("c", "w"):
        (tmp_path / d).mkdir()
    tr = tmp_path / "waity.jsonl"
    write_console_log(tr)
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "idle", "sessionId": f"s-{pid}"}   # never the host's /proc
    app.transcript_for = lambda pid: str(tr) if pid == 14 else None
    app.home = lambda: {"automation": {"connected": False, "note": "Home Assistant plugs in here (infrastructure project)."},
                        "devices": []}   # the House panel without probing the LAN
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path}
    httpd.shutdown()


def test_home_is_the_coordinators_tab_house_the_top_bars_and_queued_lines_look_like_his_own_in_chrome(desk):
    shots = os.environ.get("CFG1407_SHOTS") or str(desk["tmp"])
    os.makedirs(shots, exist_ok=True)
    r = subprocess.run(["node", os.path.join(HERE, "homequeue.check.mjs"), desk["base"], shots], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]

    # CFG-1407: the Coordinator's tab is titled "Home" (not in capitals), still without ×; its tooltip still names the session
    c = out["coord"]
    assert c["key"] == "cfg-agent-fleet" and c["name"] == "Home" and c["close"] is False, c
    assert "cfg-agent-fleet" in c["title"], c
    assert out["others"] and all(t["name"] != "Home" and t["close"] for t in out["others"]), out["others"]
    # the top bar's smart-home item is "House": label, tooltip, its dots' tooltip, its panel's heading — no "Home" left there
    h = out["house"]
    assert h["label"] == "House" and h["title"].startswith("House"), h
    assert h["dotsTitle"].startswith("House") and h["dotTitles"] and all(t.startswith("House") for t in h["dotTitles"]), h
    assert out["navLabels"][0] == "House" and "Home" not in out["navLabels"], out["navLabels"]
    assert "House automation" in out["housePanel"] and "Home automation" not in out["housePanel"], out["housePanel"]
    for s in (h["label"], h["title"], h["dotsTitle"]):
        assert "Home" not in s.replace("Home Assistant", ""), s

    # CFG-1405 chat mode: the queued line in the input box's own text colour and size, at full strength
    q = out["chat"]
    assert q["shown"] and q["con"] is False, q
    assert q["text"]["color"] == q["input"]["color"] and q["text"]["size"] == q["input"]["size"], q
    assert q["state"]["color"] == q["input"]["color"] and q["state"]["size"] == q["input"]["size"], q
    assert q["text"]["alpha"] == 1, q
    assert q["refused"] == "rgb(229, 83, 75)", q   # a refused line keeps its red reason
    # CFG-1405 console mode: his console line's colour and background — his own settings (#ffaa33 on #203040)
    k = out["console"]
    assert k["shown"] and k["con"] is True and k["user"], k
    assert k["user"]["color"] == "rgb(255, 170, 51)" and k["text"]["color"] == k["user"]["color"], k
    assert k["text"]["paint"] == k["user"]["paint"], k
    assert k["text"]["alpha"] == 1 and k["user"]["alpha"] == 1, k
    assert k["refused"] == "rgb(229, 83, 75)", k
    # … and when he changes his line's colour in the console's gear, the queue follows at once
    g = out["changed"]
    assert g["user"]["color"] == "rgb(102, 221, 255)" and g["text"]["color"] == g["user"]["color"] and g["text"]["paint"] == g["user"]["paint"], g
    for name in ("cfg1407-tabs.png", "cfg1407-topbar.png", "cfg1405-chat.png", "cfg1405-console.png"):
        assert os.path.getsize(os.path.join(shots, name)) > 3000, name
