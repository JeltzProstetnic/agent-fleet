"""CFG-1714 (the owner 2026-12-23: "the lower taskbar must autohide like the other autohide panel just vertically"; 18:09
"and the bottom task bar still doesnt autohide") in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test
server: the bottom taskbar is hidden at rest, comes in at the bottom edge after the edge panels' 300 ms, stays while its
Start menu is open, slides out 600 ms after the pointer left, overlays the desk (no widget moves) and respects reduced
motion. Measured by tests/tbhide.check.mjs."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
H = 1000   # the check's viewport height


def test_the_taskbar_hides_at_the_bottom_edge_and_comes_in_like_an_edge_panel(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "tbhide.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:4000])
    assert out["errors"] == [], out["errors"]
    # at rest: wholly below the window; the widgets use the height the bar used to take
    assert out["restHidden"] is True, f"the taskbar at rest: {out['rest']}"
    assert out["lowest"] > H - 48, f"the lowest widget ends at {out['lowest']}, inside the old taskbar band"
    # the bottom edge: not yet at 150 ms, fully in by 800 ms, over the desk — nothing moved
    assert out["at150"]["top"] >= H - 1, out["at150"]
    assert out["at800"]["bottom"] == H and out["at800"]["top"] == H - out["at800"]["h"], out["at800"]
    assert out["unmoved"] is True, "showing the taskbar moved a widget"
    # its Start menu keeps it in while the pointer is away
    assert out["startOpen"] is True
    assert out["withMenu"]["bottom"] == H, out["withMenu"]
    # menu closed, pointer away: still in at 250 ms, gone by 1200 ms
    assert out["menuClosed"] is True
    assert out["after250"]["bottom"] == H, out["after250"]
    assert out["after1200"]["top"] >= H - 1, f"the focus a click left on the Start button kept it: {out['after1200']}"
    # the tray's ^ pop holds it while open; closed (redrawn), it goes
    assert out["trayOpen"] is True
    assert out["withTray"]["bottom"] == H, out["withTray"]
    assert out["trayClosed"]["top"] >= H - 1, out["trayClosed"]
    # a press that began on it holds it until released
    assert out["pressed"]["bottom"] == H, out["pressed"]
    assert out["released"]["top"] >= H - 1, out["released"]
    # a question box holds it until answered
    assert out["askOpen"] is True
    assert out["withAsk"]["bottom"] == H, out["withAsk"]
    assert out["askClosed"]["top"] >= H - 1, out["askClosed"]
    # keyboard focus brings it in at once, and it goes again when focus leaves
    assert out["focused"]["bottom"] == H, out["focused"]
    assert out["tabbed"]["inBar"] is True and out["tabbed"]["bottom"] == H, out["tabbed"]
    assert out["blurred"]["top"] >= H - 1, out["blurred"]
    # reduced motion: no slide; otherwise it slides
    assert all(float(x.rstrip("s")) == 0 for x in out["reducedDuration"].split(",")), out["reducedDuration"]
    assert any(float(x.rstrip("s")) > 0 for x in out["normalDuration"].split(",")), out["normalDuration"]
