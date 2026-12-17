"""CFG-1496 in a real headless Chrome, offline — owner test: AFOS with the owner overlay (its lab = the lab's display server, here
tests/test_owner_lab.py's FakeWall serving the recorded wall and state) and its active desktop named after the lab, as the owner
had it on 2026-12-13: the brain on the right, the wiring widget closed, an empty widget at the bottom of the left column (the place
where the wiring belongs in any case). tests/owner_wiring.check.mjs measures the page:
the wiring widget sits in that slot and shows the newest wiring diagram, its tabs newest first. Writes `cfg1496-wiring-slot.png`
to `$CFG1496_SHOTS` (default the repository's gitignored `tmp/`)."""
import json
import os
import shutil
import subprocess
import urllib.request

import pytest

from aos import labwall
from test_lab_wiring import BRAIN_ONLY
from test_owner_lab import NEWEST_FIRST, FakeWall, make_afos

pytestmark = pytest.mark.owner
HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium_headless_shell-1200/chrome-headless-shell-linux64/chrome-headless-shell")
SHOTS = os.path.abspath(os.environ.get("CFG1496_SHOTS") or os.path.join(HERE, "..", "..", "..", "tmp"))


@pytest.fixture
def desk(tmp_path):
    if not (shutil.which("node") and os.path.exists(CHROME)):
        pytest.skip("node + headless Chrome needed")
    wall = FakeWall()
    httpd, base = make_afos(tmp_path, wall.url)
    app = httpd.RequestHandlerClass.app
    open(os.path.join(app.cfg.state_dir, "onboarded"), "w").close()
    req = urllib.request.Request(base + "/api/desktops/fork", data=json.dumps({"name": labwall.desk_name(), "icon": "star"}).encode(),
                                 headers={"Content-Type": "application/json"})
    assert json.loads(urllib.request.urlopen(req, timeout=10).read())["ok"]
    with open(app._dp("learned.json"), "w", encoding="utf-8") as fh:   # his desktop as it was, before any page read it
        json.dump(dict(BRAIN_ONLY, __widths__={"left": 0.25, "center": 0.45, "right": 0.3}), fh)
    yield base, wall
    httpd.shutdown()
    try:
        wall.stop()
    except OSError:
        pass


def test_the_wiring_widget_shows_the_newest_wiring_diagram_in_the_bottom_left_slot(desk):
    base, wall = desk
    os.makedirs(SHOTS, exist_ok=True)
    shot = os.path.join(SHOTS, "cfg1496-wiring-slot.png")
    r = subprocess.run(["node", os.path.join(HERE, "owner_wiring.check.mjs"), base, wall.url, shot], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    o = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(o, indent=1)[:6000])
    assert o["errors"] == [] and "fatal" not in o, (o["errors"], o.get("fatal"))
    w = o["wiring"]
    assert w and w["key"] == "lab-wiring-1" and w["col"] == "col-left" and w["index"] == w["n"] - 1, f"the bottom of the left column: {w}"
    assert o["left"] == ["projects", "lab-wiring-1"] and "empty-1" not in o["empties"], (o["left"], o["empties"])
    assert o["right"][0] == "lab-brain-1", o["right"]
    assert w["head"] == f"{labwall.name()} wiring", w["head"]
    assert [t["on"] for t in w["tabs"]] == [True, False, False] and w["tabs"][0]["text"] == "wiring creature", w["tabs"]
    assert w["src"].endswith("/viewer/" + NEWEST_FIRST[0]) and o["viewer"] == NEWEST_FIRST[0], (w["src"], o["viewer"])
    assert w["rect"]["w"] > 200 and w["rect"]["h"] > 150, w["rect"]
    assert o["stored"]["widgets"] == {"lab-brain-1": "brain", "lab-wiring-1": "wiring"} and o["stored"]["empty"] == ["empty-2"], o["stored"]
    assert os.path.exists(shot)
