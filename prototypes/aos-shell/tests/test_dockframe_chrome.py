"""CFG-1676 (the user 2026-12-22: "screenshot only the browser, not the page within. the page within becomes a symbol or something
on widget background color, the browser controls and title bar etc appear to stay"; Q-1676-FRAME "Drawn frame"): in a real
headless Chrome against a test server, a top-bar menu makes the docked website's window step aside (CFG-1587) and AFOS draws its
frame in its place — exactly over the slot, the window's tabs with the active one lit, the address with the host emphasised, the
page area in the widget's colour with one symbol in its middle — and the frame is gone the moment the window is back. Nothing
is captured: the frame is drawn from the mirror the page already has. The screenshot lands in $CFG1676_SHOT (default: tmp_path)."""
import json
import os
import shutil
import subprocess

import pytest

from test_topmenus_chrome import base  # noqa: F401 — the same throwaway AFOS server

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def _near(a, b, tol=1.0):
    return a is not None and b is not None and all(abs(a[k] - b[k]) <= tol for k in ("left", "top", "width", "height"))


def test_cfg1676_a_covered_docked_browser_leaves_its_drawn_frame_in_place_and_only_while_covered(base, tmp_path):  # noqa: F811
    shot = os.environ.get("CFG1676_SHOT") or str(tmp_path / "cfg1676-drawn-frame.png")
    r = subprocess.run(["node", os.path.join(HERE, "dockframe.check.mjs"), base, shot], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-2000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:5000])
    assert out["errors"] == [], out["errors"]
    assert out["shown_first"] is True, "the docked window was never shown in the chat"
    assert out["shown"]["slot"] and out["shown"]["frame"] is None, f"a frame is drawn while the real window is on the screen: {out['shown']}"
    assert out["menu_open"] and out["hid"], "the top-bar menu did not make the docked window step aside"
    c = out["covered"]
    assert c["frame"], f"no frame drawn while the window steps aside for the menu: {c}"
    assert _near(c["frame"], c["slot"]), f"the frame {c['frame']} is not where the window sits, the slot {c['slot']}"
    # the strip on top, the address row below it, the page area filling the rest, all as wide as the frame
    assert _near({**c["strip"], "height": 0}, {**c["frame"], "height": 0}) and c["strip"]["height"] >= 24, c["strip"]
    assert abs(c["bar"]["top"] - (c["strip"]["top"] + c["strip"]["height"])) <= 1 and c["bar"]["height"] >= 24, c["bar"]
    assert abs(c["page"]["top"] - (c["bar"]["top"] + c["bar"]["height"])) <= 1, c["page"]
    assert abs((c["page"]["top"] + c["page"]["height"]) - (c["frame"]["top"] + c["frame"]["height"])) <= 1.5, c["page"]
    assert [t["title"] for t in c["tabs"]] == ["Inbox — Mail", "Example docs", "New Tab"], c["tabs"]
    assert [t["on"] for t in c["tabs"]] == [False, True, False], c["tabs"]
    assert all(t["icon"] for t in c["tabs"]), c["tabs"]
    assert c["host"] == "www.example.org" and c["addr"].replace(" ", "") == "www.example.org/docs/page", (c["host"], c["addr"])
    assert int(c["hostWeight"]) > int(c["restWeight"]), (c["hostWeight"], c["restWeight"])
    # one symbol, centred in the page area; the page area wears the widget's own background
    sx, sy = c["sym"]["left"] + c["sym"]["width"] / 2, c["sym"]["top"] + c["sym"]["height"] / 2
    px, py = c["page"]["left"] + c["page"]["width"] / 2, c["page"]["top"] + c["page"]["height"] / 2
    assert abs(sx - px) <= 2 and abs(sy - py) <= 2 and c["sym"]["width"] >= 32, (c["sym"], c["page"])
    assert c["areaBg"] in c["pageBg"], (c["pageBg"], c["areaBg"])
    assert c["pointer"] == "none", "the drawn frame must take no click"
    assert out["menu_closed"] and out["back"], "the window did not come back when the menu closed"
    assert out["after"]["frame"] is None, f"the frame stays after the real window is back: {out['after']}"
    assert os.path.getsize(shot) > 5000, shot
