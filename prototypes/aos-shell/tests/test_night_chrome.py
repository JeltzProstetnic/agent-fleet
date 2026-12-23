"""CFG-1259 (UN-111: care, loop, AFK and DND made intuitive) and CFG-1269 (UN-118: usage) in a real headless Chrome,
offline: a test server whose HOME is tmp_path (DND, AFK and care on, alpha looping, sidecars, cswap's weekly window, a GPI
job beside a service, parked decisions), whose fleet-session.sh and afd are stubs that log what they get. Measured by
tests/night.check.mjs; the lines the controls type are checked in the stubs' logs. No real session, file or AFD is touched."""
import json
import os
import shutil
import subprocess
import threading
import time

import pytest

import server
from test_night_server import AFD_STUB, FS_STUB, HANDOVER, PROFILE, _exe, _state, calls

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs, afd = _exe(tmp_path / "fs.sh", FS_STUB), _exe(tmp_path / "afd", AFD_STUB)
    # alpha runs in a worktree of its project (CFG-1531): its tab carries the badge, the Coordinator's does not
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\nalpha: busy, pid 21, context 55 %, worktree slice-1 on wt/slice-1\n")
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text(PROFILE)
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| alpha | P1 | — | `~/alpha` | x | w | code | active | n |\n")
    for d in ("c", "alpha/docs"):
        (tmp_path / d).mkdir(parents=True)
    (tmp_path / "alpha" / "docs" / "pending-voices.md").write_text(HANDOVER)
    git = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@x", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@x",
           "PATH": os.environ["PATH"], "HOME": str(tmp_path), "GIT_CONFIG_NOSYSTEM": "1"}
    for argv in (["git", "init", "-q"], ["git", "add", "-A"], ["git", "commit", "-qm", "voices: pass 2 queued"]):
        subprocess.run(argv, cwd=tmp_path / "alpha", env=git, check=True, capture_output=True)   # the audit log's "Now:" project
    _state(tmp_path)
    records = {11: {"status": "idle", "sessionId": "s-coord"}, 21: {"status": "busy", "sessionId": "s-alpha"}}
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs), afd_cli=str(afd))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: records.get(pid)   # never the host's /proc
    app.transcript_for = lambda pid: None
    app.sleep = lambda s: time.sleep(min(s, 0.05))       # the Coordinator's lines still one after the other, quickly
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path}
    httpd.shutdown()


def test_the_moon_the_account_chip_and_the_session_tabs_in_chrome(desk):
    r = subprocess.run(["node", os.path.join(HERE, "night.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-2500:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    time.sleep(1.0)   # the Coordinator's last line is typed by the server's own thread
    sent = [(c[1], c[2]) for c in calls(desk["tmp"])]
    afd = (desk["tmp"] / "afd.log").read_text().splitlines() if (desk["tmp"] / "afd.log").exists() else []
    print(json.dumps(out, indent=1))
    print("typed:", sent, "| afd:", afd)
    assert out["errors"] == [], out["errors"]
    # the top line: the long-running job, never a service, never the old "Now:" line (UN-118) — since CFG-1402 a "Jobs"
    # block with one bar per entry (no "+n" for one), the job's words in its dropdown
    assert out["top"]["tasks"] == ["Voice batch alpha · 5 % · IndexTTS-2"] and out["top"]["focus"] == "Jobs", out["top"]
    assert out["top"]["bars"] == ["run"], out["top"]
    assert "Now:" not in out["top"]["focus"] and "aos-shell prototype" not in out["top"]["focus"]
    assert out["top"]["bar"] == ["account", "moon", "moon-more", "minimize", "fullscreen", "repack", "power"], out["top"]["bar"]   # CFG-1728: fullscreen in the maximize slot
    # the account chip (UN-115): the name, the DND symbol, a thin weekly bar at 90 % in the red band, left of the moon
    a = out["acct"]
    assert a["name"] == "Anna" and a["status"] == "dnd" and a["sym"] and a["leftOfMoon"], a
    assert 85 <= a["week"] <= 95 and a["weekBand"] == "red" and a["weekH"] <= 4 and "ultra · 90 %" in a["title"], a
    # the moon: no placeholder any more (Q-AFOS-NIGHT); red while DND is on, AFK with it (CFG-1383: "d.n.d. -> symbol is red",
    # "both together: red" — it was yellow before), and a moon since care watches every live session here
    assert out["moon"]["on"] and not out["moon"]["nyi"] and out["moonColor"] in ("rgb(229, 83, 75)",), (out["moon"], out["moonColor"])
    assert out["moon"]["icon"] == "moon" and out["moon"]["tone"] == "red", out["moon"]
    # the session tab (Q-AFOS-TABSTATE, CFG-1269): ↻ on with what is left, ▾, ☾, the badge, the ring in its CRI colour
    t = out["tab"]
    # the label is the 3-letter short name since UN-093 (CFG-1228: "cfg, …"); the full name stays in the tab's tooltip
    assert t["label"] == "alp" and t["loopOn"] and "round 2 · 4 restart(s) left of 5" in t["loopTitle"] and t["more"] == "▾", t
    assert t["care"] == "☾" and "care" in t["careTitle"] and t["badge"] == "2" and "Q-ALPHA-1" in t["badgeTitle"], t
    assert t["band"] == "orange" and t["arc"] == "rgb(240, 136, 62)" and "63 %" in t["ringTitle"] and "630k" in t["ringTitle"], t
    assert t["wt"] == "worktree: slice-1" and "on branch wt/slice-1" in t["wtTitle"], t   # CFG-1531
    assert out["coordTab"] == {"ring": "green", "care": False, "loop": True, "wt": False}, out["coordTab"]
    # the moon's ▾: the parts as switches, care's scope and limit, the parked decisions with their count
    m = out["menu"]
    assert m["sw"] == ["dnd:on", "afk:on", "care:on"] and m["scope"] == ["alpha:true"] and m["every"] is False, m   # the caretaker never in its own scope
    assert m["limit"] == "80" and m["parkedHd"] == "Parked decisions (2)" and len(m["parked"]) == 2 and "Q-ALPHA-1" in m["parked"][0], m
    assert m["limitRange"] == "50-90" and "(50–90 %)" in m["limitTitle"], m   # CFG-1458
    assert out["parkedOpens"] == "alpha"
    assert "Good morning" in out["moonToast"], out["moonToast"]
    assert out["loopMenu"] == ["on", "count", "until", "items", "off"] and out["loopMenuClosed"], out
    # Settings › Audit log holds the old "Now:" line; the account panel took "What I know about you" and the onboarding
    assert out["settings"]["audit"].startswith("Audit log") and "Now:" in out["settings"]["audit"] and "alpha" in out["settings"]["audit"], out["settings"]
    assert "What I know about you" not in out["settings"]["rows"], out["settings"]
    ac = out["account"]
    assert ac["lit"] and ac["head"] == "Anna" and ac["rows"] == ["What I know about you", "Run onboarding again"], ac
    assert ac["under"] and ac["fromPx"] <= 12.5, f"the account panel opens under its chip at the right, its notes small: {ac}"
    assert ac["nyi"] == ["account-projects", "account-platforms", "account-documents", "account-vault", "account-tokens"], ac
    assert any("ultra" in w and "90 %" in w for w in ac["weeks"]), ac
    assert out["insight"] == "What may I read to know you better?"
    # what the clicks typed: into the Coordinator, and into alpha's own session; AFK through afd
    assert [l for p, l in sent if p == "cfg-agent-fleet"] == ["care alpha 85", "dnd off", "care off"], sent
    assert [l for p, l in sent if p == "alpha"] == ["loop off", "loop 3"], sent
    assert afd == ["afk off"], afd
