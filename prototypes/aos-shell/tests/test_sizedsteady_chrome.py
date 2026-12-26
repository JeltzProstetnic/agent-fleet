"""CFG-1772 reopened (the owner 2026-12-26 22:0x: "i still see the strange people widget resizing bug"), reproduced on a copy of his
Mixed desktop's layout: a Columns desk with heights he dragged. Every full redraw built Projects anew and the page styled it once
with its use weight (flex-grow 4 x weight) before sizeRows gave it his dragged share; `.area { transition: flex-grow .5s }` then
animated between the two — measured on his layout: Projects 574 -> 1034 -> 574 px, People 483 -> 131 -> 483, Entertainment
127 -> 20 -> 127 over half a second, on every quiet look that redrew the desk. Measured by tests/sizedsteady.check.mjs on
test_msgs_chrome's offline desk with dragged heights in both side columns: on every frame of every redraw path, every widget
keeps its height, and no widget runs a flex-grow transition after it."""
import json
import os
import subprocess

from test_msgs_chrome import desk, HERE, pytestmark  # noqa: F401 — the fixture: fixture mail, no IMAP


def test_dragged_heights_hold_on_every_frame_of_a_redraw(desk):
    r = subprocess.run(["node", os.path.join(HERE, "sizedsteady.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    assert out["errors"] == [], out["errors"]
    assert out["sized"] == {"ok": True} and out["pane"].get("ok") is True, out
    assert any(c == "c1" and any(w.startswith("pane-") for w in ws) for c, ws in out["layout"]), out["layout"]   # the browser widget
    left = dict(out["layout"])["left"]
    assert {"projects*", "people*", "entertainment*"} <= set(left), out["layout"]   # his column: all three with dragged heights
    for name, s in out["steps"].items():
        assert s["anims"] == [], (name, s["anims"])   # no widget animates its flex-grow after the redraw
        assert s["frames"] == [s["was"]], (name, s["frames"])   # one set of heights on every frame: nothing jumps and grows back
        assert s["now"] == s["was"], (name, s)
