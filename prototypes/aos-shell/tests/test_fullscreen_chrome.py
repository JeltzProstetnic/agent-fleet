"""CFG-1728 (the owner 2026-12-23 18:03: "afos needs a fullscreen button top right, so i can fullscreen its browser tab and
unfullscreen it"): measured in a real headless Chrome (tests/fullscreen.check.mjs) on the messages fixture's desk — the button
sits in the top right left of ×, a click enters fullscreen, the next leaves it, and its label follows the state, also when the
browser ends fullscreen itself (Esc)."""
import json
import os
import subprocess

from test_msgs_chrome import desk, HERE, pytestmark  # noqa: F401 — a test server with a desk, never the live one

ENTER, LEAVE = "Full screen", "Leave full screen"


def test_the_fullscreen_button_enters_and_leaves_fullscreen(desk):
    r = subprocess.run(["node", os.path.join(HERE, "fullscreen.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    assert out["errors"] == [], out["errors"]
    b = out["before"]
    assert b["exists"] and b["visible"] and b["leftOfPower"] and not b["nyi"] and not b["full"], b
    assert b["label"] == ENTER and b["pressed"] == "false", b
    assert out["on"]["full"] and out["on"]["label"] == LEAVE and out["on"]["pressed"] == "true", out["on"]
    assert not out["off"]["full"] and out["off"]["label"] == ENTER, out["off"]
    assert not out["esc"]["full"] and out["esc"]["label"] == ENTER and out["esc"]["pressed"] == "false", out["esc"]
