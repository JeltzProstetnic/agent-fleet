"""CFG-1346 (UN-133) in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server: the auto-collapse panels,
the easier variant (the DEV 2026-12-08: "a whole length of window border edge strip for a single hover panel"; the look agreed
~06:4x: "the edge strip must be thin, it needs neither title nor icon", hover opens after 300 ms over the content, styled like
the person panel, closes 600 ms after the pointer leaves unless pinned, a pin icon in its header, a click on the strip pins
it). Measured by tests/edges.check.mjs on the default Columns and on the Mosaic. A screenshot of the desk with the pinned-open
panel lands where the caller says (CFG1346_SHOTS, default the repository's gitignored tmp/)."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SHOTS = os.environ.get("CFG1346_SHOTS") or os.path.join(HERE, "..", "..", "..", "tmp")


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_an_edge_strip_opens_its_panel_on_hover_closes_it_and_pins_it(desk, layout):  # noqa: F811
    os.makedirs(SHOTS, exist_ok=True)
    shot = os.path.abspath(os.path.join(SHOTS, f"cfg1346-edge-panel-{layout}.png"))
    r = subprocess.run(["node", os.path.join(HERE, "edges.check.mjs"), desk["base"], layout, shot], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:8000])
    print("screenshot:", shot)
    assert out["errors"] == [], out["errors"]
    # the menu: every edge, all free at first
    assert [(m["edge"], m["disabled"]) for m in out["menu1"]] == [("left", False), ("right", False), ("top", False), ("bottom", False)], out["menu1"]
    # Projects left the desk for the left edge: a thin strip along the whole length of that edge, no title, no icon, closed
    a = out["afterPut"]
    assert a["onDesk"] is False and a["group"] and a["w"] == "projects" and a["open"] is False, a
    s, d = a["strip"], a["desk"]
    assert 4 <= s["w"] <= 6, f"the strip is {s['w']} px wide"
    assert abs(s["x"] - d["x"]) <= 1 and abs(s["y"] - d["y"]) <= 1 and abs(s["h"] - d["h"]) <= 1, (s, d)
    assert a["stripStyle"]["text"] == "", "the strip carries neither title nor icon"
    assert a["stripStyle"]["bg"] in ("rgb(242, 184, 75)", "rgba(242, 184, 75, 1)"), a["stripStyle"]   # the theme's accent
    assert float(a["stripStyle"]["opacity"]) < float(out["hoverOpacity"]) <= 1, (a["stripStyle"], out["hoverOpacity"])   # brighter on hover
    # hover: not open at 150 ms, open by 700 ms, in view, styled like the person panel, holding Projects; nothing on the desk moved
    assert out["at150"] is False
    o = out["at700"]
    assert o["open"] and o["inView"] and o["drawerLook"] and o["holds"] == ["projects"], o
    assert o["panel"]["x"] <= 12 and o["panel"]["w"] >= 300, o["panel"]
    assert out["deskUnmoved"] is True, "the panel pushed something on the desk aside"
    # leaving: still open after 250 ms, closed by 1100 ms
    assert out["leave250"] is True and out["leave1100"] is False
    # the pin in its header keeps it open; Esc leaves a pinned panel open
    assert out["pinInHeader"] is True
    assert out["pinnedStays"]["open"] and out["pinnedStays"]["pinned"], out["pinnedStays"]
    assert out["pinnedAfterEsc"] is True
    # unpinned, it closes 600 ms after the pointer leaves
    assert out["unpinned250"]["open"] and not out["unpinned250"]["pinned"] and out["unpinned1100"] is False, out
    # Esc closes an unpinned open panel at once
    assert out["escOpenBefore"] is True and out["escClosed"] is True
    # a click on the strip pins it open at once, and it stays
    assert out["clickPinned"]["open"] and out["clickPinned"]["pinned"], out["clickPinned"]
    assert out["clickPinnedLater"]["open"] and out["clickPinnedLater"]["pinned"], out["clickPinnedLater"]
    # a reload keeps Projects on the left edge
    ar = out["afterReload"]
    assert ar["onDesk"] is False and ar["group"] and ar["w"] == "projects" and ar["open"] is False, ar
    # one panel per edge: Documents' menu says who holds the left edge; the server refuses a second panel there
    left = next(m for m in out["menu2"] if m["edge"] == "left")
    assert left["disabled"] is True and "Projects" in left["text"], out["menu2"]
    assert [m["disabled"] for m in out["menu2"] if m["edge"]] == [True, False, False, False], out["menu2"]
    assert out["refused"]["ok"] is False and "projects" in out["refused"]["error"], out["refused"]
    assert out["edgesNow"] == {"left": "projects", "right": "topics"}, out["edgesNow"]
    # back onto the desk from the panel's own ⇥: its menu offers that first and marks its own edge
    assert out["menu3"][0]["back"] is True, out["menu3"]
    assert next(m for m in out["menu3"] if m["edge"] == "left")["disabled"] is True
    assert out["backOnDesk"] is True and out["leftGone"] is True
    assert os.path.getsize(shot) > 10000, shot


def test_a_side_column_dragged_below_its_minimum_folds_onto_its_edge_and_its_strip_dragged_inward_restores_it(desk):  # noqa: F811
    """CFG-1580 (the owner 2026-12-18; Q-1580-RESTORE "Drag the strip inward"), measured by tests/edgecol.check.mjs."""
    r = subprocess.run(["node", os.path.join(HERE, "edgecol.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    assert out["errors"] == [], out["errors"]
    kids = out["before"]["kids"]
    assert not out["before"]["hidden"] and kids, out["before"]
    assert out["foldingCue"] == ["left"], "while dragged past its minimum the column says it will fold"
    f = out["afterFold"]
    assert f["edgecols"] == {"left": "left"} and f["left"]["hidden"] is True, f
    assert f["edge"]["group"] and f["edge"]["col"] == "left" and f["edge"]["holds"] == kids and not f["edge"]["open"], f
    assert 30 <= f["strip"]["w"] <= 40, f["strip"]   # CFG-1716: on the left edge the strip is a rail of side buttons
    assert abs(f["fill"]) <= 2, f"the remaining columns leave {f['fill']} px of the desk unused"
    assert out["hover"]["open"] and out["hover"]["holds"] == kids and out["left"] is False, (out["hover"], out["left"])
    assert out["clicked"]["open"] and out["clicked"]["pinned"], out["clicked"]
    assert not out["unpinned"]["open"] and not out["unpinned"]["pinned"], out["unpinned"]
    ar = out["afterReload"]
    assert ar["left"]["hidden"] and ar["edge"]["col"] == "left" and ar["edge"]["holds"] == kids, ar
    assert out["pulling"] is True, "dragged inward far enough, the button says it will put the column back"
    a = out["afterRestore"]
    assert a["edgecols"] == {} and not a["edge"]["group"], a
    assert not a["left"]["hidden"] and a["left"]["kids"] == kids, a
    assert abs(a["left"]["w"] - 220) <= 3, f"back at {a['left']['w']} px, its minimum is 220"
    assert abs(a["fill"]) <= 2, a
    t = out["takenEdge"]
    assert t["edgecols"] == {} and not t["right"]["hidden"] and 215 <= t["right"]["w"] <= 230, t


def test_a_folded_column_keeps_its_widgets_heights_and_has_its_ctrl_handle(desk):  # noqa: F811
    """CFG-1660 (the owner 2026-12-22: in the right panel Documents took the height and Ctrl showed no handle above it),
    measured by tests/edgeheights.check.mjs."""
    r = subprocess.run(["node", os.path.join(HERE, "edgeheights.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:4000])
    assert out["errors"] == [], out["errors"]
    assert all(v.get("ok") for v in out["setup"].values()), out["setup"]
    p = out["panel"]
    assert out["strip"] and p["open"] and set(p["holds"]) >= {"next", "topics"}, p
    assert p["next"] > 3 * p["topics"], f"What's next keeps its share over Documents (2.33 : 0.017): {p}"
    pair = {tuple(h) for h in out["handles"]}
    assert ("next", "topics") in pair or ("topics", "next") in pair, f"under Ctrl the handle between them: {out['handles']}"
