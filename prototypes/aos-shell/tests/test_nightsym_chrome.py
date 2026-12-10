"""CFG-1383 in a real headless Chrome, offline. The DEV 2026-12-08 verbatim: "afk/dnd/care symbol top left: c a r e o f f should
show sun instead of moon, d.n.d. -> symbol is red, a.f.k. -> symbol is yellow, both together: red" + "partial care: come up
with something between sun and moon or half sun or idk what is most fitting". A test server whose HOME is tmp_path, with
three live sessions (the Coordinator, alpha, lab) from a stub fleet-session.sh; tests/nightsym.check.mjs writes each
state into that HOME as the fleet does (~/.afd-dnd, ~/.afd-afk, ~/.afd-care) and measures the night control in the top bar:
care off a sun, care for every live session the moon, care for alpha only (lab runs too) a sun at the horizon; red under
DND (with AFK too), yellow under AFK alone, the bar's grey otherwise, the disc filled when coloured. The screenshot of every
state side by side lands in $CFG1383_SHOTS (default /tmp/claude-1000). No real session, file or AFD is touched."""
import json
import os
import shutil
import subprocess
import threading
import time

import pytest

import server
from test_night_server import AFD_STUB, FS_STUB, PROFILE, _exe

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SHOTS = os.environ.get("CFG1383_SHOTS", "/tmp/claude-1000")
SESSIONS = {"cfg-agent-fleet": (11, "idle"), "alpha": (21, "busy"), "lab": (31, "idle")}
RED, YELLOW, GREY = "rgb(229, 83, 75)", "rgb(242, 184, 75)", "rgb(154, 166, 184)"   # #e5534b, --acc, --ink2


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs, afd = _exe(tmp_path / "fs.sh", FS_STUB), _exe(tmp_path / "afd", AFD_STUB)
    (tmp_path / "list.txt").write_text("".join(f"{n}: {st}, pid {pid}, context 30 %\n" for n, (pid, st) in SESSIONS.items()))
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text(PROFILE)
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    rows = "".join(f"| {n} | P1 | — | `~/{n}` | x | w | code | active | n |\n" for n in SESSIONS)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    for n in SESSIONS:
        (tmp_path / n).mkdir()
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs), afd_cli=str(afd))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": next(st for n, (p, st) in SESSIONS.items() if p == pid), "sessionId": f"s-{pid}"}
    app.transcript_for = lambda pid: None
    app.sleep = lambda s: time.sleep(min(s, 0.05))
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path}
    httpd.shutdown()


# state → (shape, colour); the disc is filled exactly when the symbol is coloured
WANT = {"off": ("sun", GREY), "afk": ("sun", YELLOW), "dnd": ("sun", RED), "afk+dnd": ("sun", RED),
        "care": ("moon", GREY), "care+afk+dnd": ("moon", RED), "care scoped to all": ("moon", GREY),
        "partial": ("dusk", GREY), "partial+afk": ("dusk", YELLOW), "partial+dnd": ("dusk", RED), "armed": ("sun", GREY)}


def test_the_night_control_shows_care_by_its_shape_and_afk_dnd_by_its_colour(desk):
    os.makedirs(SHOTS, exist_ok=True)
    shot = os.path.join(SHOTS, "cfg1383-night-symbol-states.png")
    r = subprocess.run(["node", os.path.join(HERE, "nightsym.check.mjs"), desk["base"], str(desk["tmp"]), shot],
                       capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    assert out["errors"] == [], out["errors"]
    got = {s["name"]: (s["shape"], s["color"]) for s in out["states"]}
    print("measured:", got)
    assert got == WANT, got
    for s in out["states"]:
        assert s["icon"] == s["shape"], f"{s['name']}: the button says {s['icon']} but draws {s['shape']}"
        coloured = s["color"] != GREY
        assert (s["discFill"] == s["color"]) is coloured, f"{s['name']}: disc fill {s['discFill']} with colour {s['color']}"
        assert s["discStroke"] == s["color"], f"{s['name']}: the outline is {s['discStroke']}, not the symbol's colour {s['color']}"
        assert s["night"] is (s["name"] in ("dnd", "afk+dnd", "care+afk+dnd", "partial+dnd")), s   # a click is good morning under DND
        assert 15 <= s["w"] <= 18, f"{s['name']}: drawn {s['w']} px wide"
    titles = {s["name"]: s["title"].split("\n")[0] for s in out["states"]}
    assert titles["partial"] == "Now: care for alpha only — not lab · no DND, no AFK", titles["partial"]
    assert titles["care+afk+dnd"] == "Now: care for every live session · do not disturb and AFK", titles["care+afk+dnd"]
    assert titles["off"] == "Now: care is off · no DND, no AFK" and titles["armed"].startswith("Now: care is armed"), titles
    assert os.path.getsize(shot) > 3000, shot
