"""CFG-1402 in a real headless Chrome, offline (the DEV 2026-12-09: "they should appear right of infrastructure under the title
Jobs, with up to three bars below, and the dropdown show the details. afos update stays where it is"; then "home should be
first, then infrastructure, then performance, then jobs and then settings"): a test server whose HOME is tmp_path, with two
GPI jobs beside a service and the card's leases from a fixture (one held, two queued) — five entries, so three bars and
"+2". Measured by tests/jobs.check.mjs: the top bar's order, the block's title and bars, the dropdown's details, a poll that
changes nothing touches nothing and takes no focus, a poll that moves a job updates the open dropdown in place, Esc and an
outside click close it. No real session, file or AFD is touched; AOS_JOBS_PNG names where the screenshot goes."""
import json
import os
import shutil
import subprocess
import threading
import time

import pytest

import server
from test_night_server import FS_STUB, PROFILE, _exe

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")

NOW_MS = int(time.time() * 1000)
LEASES = {"capacity": 18420, "used": 8700, "free": 9720, "unit": "MiB", "server_now": NOW_MS,
          "active": [{"project": "alpha", "job": "voice-batch", "amount": 8700, "granted_at": NOW_MS - 20 * 60000}],
          "queue": [{"project": "lab", "job": "train", "amount": 12000, "position": 1},
                    {"project": "notes", "job": "render", "amount": 9000, "position": 2}]}


def gpi(voice_pct):
    return {"ops": {"aos-shell": {"label": "aos-shell prototype :8431", "kind": "service", "started": 1},   # a service: never a job
                    "voice": {"label": "Voice batch alpha", "pct": voice_pct, "detail": "IndexTTS-2", "started": 2},
                    "pass2": {"label": "ALP-2073 pass 2", "seq_index": 2, "seq_total": 4, "started": 3}}, "updated": 3}


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", FS_STUB)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\n")
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text(PROFILE)
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n")
    (tmp_path / "c").mkdir()
    (tmp_path / ".claude").mkdir()
    state = tmp_path / ".claude" / ".gpi-state.json"
    state.write_text(json.dumps(gpi(40)))
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "idle", "sessionId": "s-coord"}   # never the host's /proc
    app.transcript_for = lambda pid: None
    app.lease_raw = lambda: LEASES
    app.tmux_live = lambda: None   # tmux not asked: no job is dropped for a missing tmux session
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "state": state}
    httpd.shutdown()


def test_jobs_block_right_of_performance_with_three_bars_and_a_dropdown_of_details_in_chrome(desk):
    shot = os.environ.get("AOS_JOBS_PNG") or str(desk["tmp"] / "jobs.png")
    r = subprocess.run(["node", os.path.join(HERE, "jobs.check.mjs"), desk["base"], str(desk["state"]), json.dumps(gpi(70)), shot],
                       capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-2500:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    # the top bar, left to right (the DEV: "home should be first, then infrastructure, then performance, then jobs and then
    # settings"); the AFOS-update notice keeps its place left of them all (tests/test_build_id.py pins its markup)
    assert out["order"] == ["home", "infrastructure", "performance", "jobs", "settings"], out["order"]
    assert out["leftToRight"] is True and out["overlaps"] == [], out
    # the block: the title "Jobs" with "+2" (five entries, three bars), the bars in the server's order — the job at 40 %, the
    # job without a progress (empty), the held lease (full); never the service
    s = out["strip"]
    assert s["head"] == "Jobs" and s["more"] == "+2" and s["text"] == "Jobs+2", s
    assert [b["state"] for b in s["bars"]] == ["run", "run", "held"], s["bars"]
    assert [round(b["fill"]) for b in s["bars"]] == [40, 0, 100], s["bars"]
    assert s["barsBelow"] and s["inBar"] and "click: the details" in s["title"], s
    # the dropdown: every entry's details, in the same order, under the block
    m = out["menu"]
    assert m["open"] and m["head"] == "Jobs (5)" and m["under"], m
    assert m["rows"] == ["Voice batch alpha · 40 % · IndexTTS-2", "2/4 ALP-2073 pass 2 · …", "GPU · alpha voice-batch · 8.5 GiB · 20 min",
                         "GPU queued #1 · lab train · 11.7 GiB", "GPU queued #2 · notes render · 8.8 GiB"], m["rows"]
    assert m["states"] == ["run", "run", "held", "queued", "queued"] and m["gpu"] == [False, False, True, True, True], m
    assert not any("aos-shell" in x for x in m["rows"])
    # quiet (CFG-1392): polls that change nothing touch nothing, keep the chat box's focus, start no timer
    q = out["quiet"]
    assert q["mutations"] == 0 and q["focus"] == "chat-in" and q["open"] and q["timers"] is True, q
    # a poll that moves a job: the bar and the open dropdown follow, in place, the focus stays
    u = out["update"]
    assert u["open"] and u["focus"] == "chat-in" and round(u["fill"]) == 70 and u["row"] == "Voice batch alpha · 70 % · IndexTTS-2", u
    # Esc closes it, a click elsewhere closes it, a second click on the block closes it
    assert out["esc"] is True and out["outside"] is True and out["toggle"] is True, out
    assert os.path.getsize(shot) > 5000, shot
