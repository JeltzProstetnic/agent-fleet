"""CFG-1716 (UN-140; the owner 2026-12-23: "the current leftmost columns widgets become separate side buttons that each
collapse/uncollapse their respective side panel. when more than one is pinned, they share vertical space by 50:50 by default or
the last persisted value for the pairing") in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server.
Measured by tests/sides.check.mjs."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def test_the_folded_left_column_is_a_rail_of_side_buttons_one_per_widget(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "sides.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:8000])
    assert out["errors"] == [], out["errors"]
    assert all(v.get("ok") for v in out["setup"].values()), out["setup"]
    kids = out["kids"]
    assert len(kids) == 3 and "entertainment" in kids, kids
    p0, p1, p2 = kids
    f = out["folded"]
    # one button per widget of the column, in its order, none pressed; no single strip; every panel closed
    assert f["group"] and not f["strip"], f
    assert [b["w"] for b in f["buttons"]] == kids, f["buttons"]
    assert all(b["pressed"] == "false" and b["label"] for b in f["buttons"]), f["buttons"]
    assert all(not p["open"] for p in f["panels"].values()) and set(f["panels"]) == set(kids), f["panels"]
    assert all(f["panels"][k]["holds"] == [k] for k in kids), f["panels"]
    # one click: that panel alone pinned, its button pressed; the desk narrows by the panel, no widget is redrawn
    o = out["one"]
    assert o["pinned"] == [p0], o
    assert [b["pressed"] for b in o["buttons"]] == ["true", "false", "false"], o["buttons"]
    assert out["sameNodes"] is True, "toggling a side panel redrew widgets"
    pw = o["panels"][p0]["rect"]["w"]
    assert 300 <= pw <= 420, pw
    assert 0 <= (o["chat"] - f["chat"]) - pw <= 12, (f["chat"], o["chat"], pw)   # the panel's width and its gap, no more
    # two pinned: stacked, 50:50, one divider; the chat does not move again
    t = out["two"]
    assert t["pinned"] == [p0, p1] and t["dividers"] == 1, t
    assert abs(t["ratio"] - 0.5) <= 0.01, t["ratio"]
    assert t["panels"][p0]["rect"]["y"] < t["panels"][p1]["rect"]["y"]
    assert t["panels"][p0]["rect"]["x"] == t["panels"][p1]["rect"]["x"]
    assert abs(t["chat"] - o["chat"]) <= 1, (o["chat"], t["chat"])
    # the divider dragged: the ratio changes and is stored for that pair
    d = out["dragged"]
    assert d["ratio"] > 0.55, d["ratio"]
    key = "|".join(sorted([p0, p1]))
    assert key in d["stored"]["ratios"], d["stored"]
    assert d["stored"]["pins"] == {"left": [p0, p1]}, d["stored"]
    # a reload: the same pair pinned at that ratio
    rl = out["reloaded"]
    assert rl["pinned"] == [p0, p1] and abs(rl["ratio"] - d["ratio"]) <= 0.01, (rl["pinned"], rl["ratio"], d["ratio"])
    # the second collapsed alone; another pair starts at 50:50
    assert out["collapsed"]["pinned"] == [p0], out["collapsed"]["pinned"]
    ot = out["other"]
    assert ot["pinned"] == [p0, p2] and abs(ot["ratio"] - 0.5) <= 0.01, (ot["pinned"], ot["ratio"])
    # pointing at an unpinned button peeks its panel, leaving folds it
    assert out["peek"]["open"] and not out["peek"]["pinned"], out["peek"]
    assert not out["peekGone"]["open"], out["peekGone"]
    # all collapsed: nothing pinned, the chat back where the rail alone leaves it
    assert out["none"]["pinned"] == [] and abs(out["none"]["chat"] - f["chat"]) <= 1, out["none"]
    assert out["stored"]["pins"] == {} and key in out["stored"]["ratios"], out["stored"]
    # reduced motion: no slide; otherwise it slides
    assert any(float(x.rstrip("s")) > 0 for x in out["motion"].split(",")), out["motion"]
    assert all(float(x.rstrip("s")) == 0 for x in out["reduced"].split(",")), out["reduced"]
    # a button dragged into the desk: the column is back with its widgets
    assert out["restored"]["edgecols"] == {} and out["restored"]["kids"] == kids, out["restored"]
