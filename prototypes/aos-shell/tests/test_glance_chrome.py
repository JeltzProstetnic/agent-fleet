"""UN-121 (CFG-1284..1287) in a real headless Chrome, offline: a test server whose card, lease, machines and dependency
versions are fakes injected into the app — nvidia-smi, AFD, the host probe and the registries are never reached. Measured by
tests/glance.check.mjs: the four indicators under their top-row items, their colours and hovers, Settings › Versions, and
that nothing else in the row moved. The other machine with cards (the Z8) and the often-off devices are the test
installation's own (test_glance.MACHINES, OFTEN_OFF): the public core names none."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server
from aos import infra
from test_glance import GPU, INFRA, MACHINES, OFTEN_OFF, RAW_LEASES
from test_night_server import FS_STUB, PROFILE, _exe

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def _row(i, label, group, installed, latest, state, why):
    return {"id": i, "label": label, "group": group, "package": None, "installed": installed, "latest": latest, "state": state,
            "why": why, "review": None, "source": "registry"}


DEPS = {"rows": [
    _row("claude-code", "Claude Code", "tools", "2.1.280", "2.1.336", "yellow",
         "Claude Code: 2.1.336 is out (installed 2.1.280) — review pending; review scheduled Wed 2026-12-09 (CFG-1280, docs/pending-cc-cswap-update-2026-12-09.md)"),
    _row("claude-swap", "claude-swap", "tools", "1.1.0", "1.4.0", "yellow", "claude-swap: 1.4.0 is out (installed 1.1.0) — review pending"),
    _row("cc-mirror", "cc-mirror", "tools", "2.1.0", "2.1.0", "green", "cc-mirror 2.1.0 — up to date"),
    _row("tweakcc", "tweakcc", "tools", None, None, "grey", "tweakcc: not on this machine"),
    _row("node", "Node.js", "runtimes", "22.22.0", "22.22.0", "green", "Node.js 22.22.0 — up to date"),
    _row("python", "Python", "runtimes", "3.12.3", None, "red", "Python: the version check failed — latest unknown"),
    _row("mcp:playwright", "playwright", "mcp", "0.0.86", "0.0.90", "yellow", "playwright: 0.0.90 is out (installed 0.0.86) — review pending"),
    _row("mcp:pst-search", "pst-search", "mcp", None, None, "untracked", "pst-search: runs from a local path or a git checkout — no version to compare")],
    "checked": 1}


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    monkeypatch.setattr(infra, "GPU_MACHINES", MACHINES)   # what an installation's overlay names ("host", CFG-1712: gpu_machines)
    monkeypatch.setattr(infra, "OFTEN_OFF", OFTEN_OFF)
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
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "idle", "sessionId": "s-coord"}   # never the host's /proc
    app.transcript_for = lambda pid: None
    app.gpu_card = lambda: dict(GPU)            # 14746 of 24564 MiB: 60.0 %, the yellow band
    app.lease_raw = lambda: RAW_LEASES          # notes holds 8700 MiB: the tick at 35.4 %
    # CFG-1314: the Z8's two cards — 66.8 % (yellow) with infrastructure's 21500 MiB lease, 92.3 % (red) without a lease
    app.remote_load = lambda host: {"cpu": {"total": 40.0, "cores": [30.0, 50.0]},
                                    "memory": {"total_gb": 250.0, "used_gb": 62.5, "pct": 25.0, "swap_used_gb": 0.0}, "gpus": [
        {"index": 0, "name": "NVIDIA RTX PRO 4500 Blackwell", "used": 21800, "total": 32623, "util": 12, "temp": 41},
        {"index": 1, "name": "NVIDIA RTX PRO 4500 Blackwell", "used": 30100, "total": 32623, "util": 88, "temp": 63}]}
    app.remote_lease_raw = lambda res: ({"capacity": 32000, "used": 21500, "free": 10500, "unit": "MiB", "queue": [],
                                         "active": [{"project": "infrastructure", "job": "z8-llm", "amount": 21500}]}
                                        if res == "gpu:z8-0" else None)
    app.infrastructure = lambda: INFRA          # vps up, nuc down, deck off, hostinger up, robot up, AFD up
    app.deps_read = lambda: DEPS
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path}
    httpd.shutdown()


def test_the_four_indicators_under_the_top_row_in_chrome(desk):
    env = dict(os.environ, AOS_GLANCE_PNG=str(desk["tmp"] / "glance.png"))
    r = subprocess.run(["node", os.path.join(HERE, "glance.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=180, env=env)
    assert r.returncode == 0, r.stderr[-2500:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    it = out["items"]
    # CFG-1402 (the DEV 2026-12-09: "home should be first, then infrastructure, then performance, then jobs and then settings";
    # Jobs is no button: tests/test_jobs_chrome.py pins the whole row)
    assert list(it) == ["home", "infrastructure", "performance", "settings"]
    for k, g in it.items():
        assert g and g["shown"] and g["inside"] and g["below"] and g["text"] == "", (k, g)   # no text, under the label
    # CFG-1284: a thin bar like the weekly one, yellow at 60 %, the tick at the fleet's 8.5 GiB
    v = out["vram"]
    assert it["performance"]["h"] <= 4 and v["band"] == "yellow" and v["color"] == "yellow", (it["performance"], v)
    assert 58 <= v["fill"] <= 62 and 33 <= v["tick"] <= 38 and v["tickShown"], v
    assert "VRAM 14.4 of 24.0 GiB in use (60 %)" in it["performance"]["gTitle"] and "GPU load 37 % · 52 °C" in it["performance"]["gTitle"]
    assert "notes · voice-batch · 8.5 GiB" in it["performance"]["gTitle"]
    assert it["performance"]["title"].startswith("CPU, memory, GPU and leases") and "VRAM 14.4" in it["performance"]["title"]
    assert out["clickOpens"] == {"on": True, "panel": True, "hit": "performance"}, out["clickOpens"]
    # CFG-1285: one dot per machine + AFD, green / red / grey, hover = name, address, ms or "not reachable"
    d = it["infrastructure"]["dots"]
    assert [x["c"] for x in d] == ["green", "red", "grey", "green", "green", "green"], d
    assert [x["t"] for x in d] == ["vps · 203.0.113.7:22 · 31 ms", "nuc · 10.0.0.199:22 · not reachable",
                                   "deck · deck.local:22 · not reachable", "hostinger · 198.51.100.4:65002 · 48 ms",
                                   "robot · robot.local:22 · 9 ms", "AFD · afd.example.org · 120 ms"]
    assert all(3 <= x["w"] <= 7 for x in d), d
    # CFG-1286: the Settings item carries the worst dot — red (Python's check failed) over the yellows
    s = it["settings"]["dots"]
    assert [x["c"] for x in s] == ["red"] and "Python: the version check failed" in s[0]["t"], s
    assert "Python: the version check failed" in it["settings"]["title"] and it["settings"]["title"].startswith("The system's settings")
    # CFG-1287: Home's placeholders, hollow, saying what comes
    h = it["home"]["dots"]
    assert len(h) == 4 and all(x["ring"] and x["c"] not in ("green", "red", "yellow") for x in h), h
    assert "not connected yet" in it["home"]["gTitle"] and "CFG-1287" in it["home"]["gTitle"]
    assert out["moved"] is False, out["moved"]
    # Settings › Versions: grouped rows, a dot each, installed and latest, no Update button in slice 1
    dp = out["deps"]
    assert dp["h4"] == "Versions" and dp["groups"] == ["Fleet tools", "Runtimes", "MCP servers"], dp
    assert dp["order"].index("Versions") < dp["order"].index("Audit log"), dp["order"]
    assert [(x["id"], x["dot"]) for x in dp["rows"]] == [("claude-code", "yellow"), ("claude-swap", "yellow"), ("cc-mirror", "green"),
                                                         ("tweakcc", "grey"), ("node", "green"), ("python", "red"),
                                                         ("mcp:playwright", "yellow"), ("mcp:pst-search", dp["rows"][-1]["dot"])]
    assert dp["rows"][-1]["ring"] and dp["rows"][0]["cells"] == ["2.1.280", "2.1.336"] and dp["rows"][3]["cells"] == ["—", "—"]
    assert "review scheduled Wed 2026-12-09" in dp["rows"][0]["title"]
    assert all(x["act"] == 0 for x in dp["rows"]) and dp["buttons"] == 0, "no Update button in slice 1"
    assert out["tickAtZero"] == "none", out["tickAtZero"]
    # CFG-1314: three parts in the DEV's order, equal widths, each its own band and tick; the Z8 down = two grey parts, same shape
    sg = out["segs"]
    assert [s["band"] for s in sg] == ["yellow", "yellow", "red"] and not any(s["off"] for s in sg), sg
    assert sg[0]["left"] < sg[1]["left"] < sg[2]["left"] and max(s["w"] for s in sg) - min(s["w"] for s in sg) <= 1, sg
    assert 65 <= sg[1]["fill"] <= 68 and 64 <= sg[1]["tick"] <= 68 and sg[1]["tickShown"], sg[1]
    assert 91 <= sg[2]["fill"] <= 93 and not sg[2]["tickShown"], sg[2]
    assert sg[0]["title"].startswith("RTX 4090 — VRAM 14.4") and sg[1]["title"].startswith("Z8 card 0 — VRAM 21.3 of 31.9 GiB")
    assert "infrastructure · z8-llm · 21.0 GiB" in sg[1]["title"] and sg[2]["title"].startswith("Z8 card 1 — VRAM 29.4")
    assert [z["off"] for z in out["z8Down"]] == [False, True, True], out["z8Down"]
    # CFG-1314: Performance shows the Z8 after this PC — CPU, memory, each card with its own lease
    heads = [x["h4"] for x in out["perfPanel"]]
    z8 = [h for h in heads if h and h.startswith("Z8")]
    assert z8 == ["Z8 · CPU · 40 % · 2 logical processors", "Z8 · Memory",
                  "Z8 · GPU 0 · NVIDIA RTX PRO 4500 Blackwell", "Z8 · GPU 1 · NVIDIA RTX PRO 4500 Blackwell"], heads
    assert heads.index(z8[0]) > max(i for i, h in enumerate(heads) if h and h.startswith(("CPU", "Memory"))), "after this PC"
    g0 = next(x for x in out["perfPanel"] if x["h4"] == z8[2])["lines"]
    g1 = next(x for x in out["perfPanel"] if x["h4"] == z8[3])["lines"]
    assert g0[0] == "12 % busy · card 21800 / 32623 MiB · 41 °C" and g0[1] == "leased 21500 / 32000 MiB · 10500 free" and \
        any("infrastructure · z8-llm · 21500 MiB" in x for x in g0), g0
    assert g1[0] == "88 % busy · card 30100 / 32623 MiB · 63 °C" and "lease service not reachable" in g1, g1
    assert next(x for x in out["perfPanel"] if x["h4"] == "Z8 · Memory")["lines"] == ["62.5 / 250 GB in use (25 %) · swap 0 GB"]
    assert out["z8Down"][1]["title"] == "Z8 card 0 — not reachable (the Z8 does not answer)" and out["z8Down"][2]["w"] == sg[2]["w"]
    assert out["vramGone"] == "none" and "VRAM" not in out["perfTitle"], (out["vramGone"], out["perfTitle"])
