"""CFG-1373 (UN-138) in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server: layout by drag and drop.
The DEV 2026-12-08, verbatim: "each column in our layout should have its children in a parent container (so there should be a
parent container around project, people and entertainment in my mixed desktop for example) tabs should be draggable onto a
column or into a column, so users can have: two chats or webpages side by side, or their webpage with chat next to their
session with chat. and when dragging widgets or tabs, placeholders should appear that when dragged into and released, spawn
new columns or rows, and also drop targets on the hover panels should appear so widgets and tabs can be put into these."
Measured by tests/layoutdnd.check.mjs, one phase per test, on the Columns desk and on the mosaic. Screenshots land where the
caller says (CFG1373_SHOTS, default the repository's gitignored tmp/)."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SHOTS = os.path.abspath(os.environ.get("CFG1373_SHOTS") or os.path.join(HERE, "..", "..", "..", "tmp"))


def run(desk, phase, layout):  # noqa: F811
    os.makedirs(SHOTS, exist_ok=True)
    r = subprocess.run(["node", os.path.join(HERE, "layoutdnd.check.mjs"), desk["base"], phase, layout, SHOTS],
                       capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:9000])
    assert out["errors"] == [], out["errors"]
    assert "fatal" not in out, (out.get("fatal"), out.get("toast"), {k: v for k, v in out.items() if k not in ("fatal", "toast")})
    return out


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_every_column_holds_its_widgets_in_one_container_with_a_stable_id(desk, layout):  # noqa: F811
    out = run(desk, "containers", layout)
    for snap in (out["first"], out["afterReload"]):
        ws = snap["widgets"]
        assert len(ws) >= 6, ws
        assert all(w["id"] for w in ws), f"a widget outside any column container: {ws}"
        assert {w["id"] for w in ws} <= set(snap["stored"]), (ws, snap["stored"])
        kids = [k for b in snap["boxes"] for k in b["kids"]]
        assert len(kids) == len(set(kids)), "a widget in two containers"
        assert len({b["id"] for b in snap["boxes"]}) == len(snap["boxes"]), "a container id twice"
    if layout == "columns":
        assert out["first"]["stored"] == ["left", "center", "right"]
        assert [b["id"] for b in out["first"]["boxes"]] == ["left", "center", "right"]
        assert all(w["box"].split()[0] == "col" for w in out["first"]["widgets"])
        return
    # the mosaic: its clusters became columns, stored, without moving a pixel; the same ids and pixels after a reload
    stored = out["storedAfterAdopt"]
    assert stored and all(c["id"].startswith("m") for c in stored), stored
    assert out["sameAsWithout"]["equal"], out["sameAsWithout"]
    assert out["rectsAfter"] == out["rectsBefore"], (out["rectsBefore"], out["rectsAfter"])
    assert [b["id"] for b in out["afterReload"]["boxes"]] == [b["id"] for b in out["first"]["boxes"]], "the ids are stable"
    assert all("free" not in w["box"] for w in out["afterReload"]["widgets"]), out["afterReload"]["widgets"]


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_placeholders_while_a_widget_is_dragged_spawn_a_column_or_a_row(desk, layout):  # noqa: F811
    out = run(desk, "widgets", layout)
    w1 = out["w1"]
    assert w1["kinds"] == ["col", "row"] and w1["n"] >= 8, w1   # between and around columns, and between widgets in a column
    # every column that takes rows: one bar above each of its widgets and one at its bottom (the chat's column on the Columns desk:
    # the bar above the chat; the mosaic's chat column takes none)
    want = {"left": 3, "center": 1, "right": 4} if layout == "columns" else {c: len(c_rows) + 1 for c, c_rows in out["before"]["rows"].items()}
    assert w1["rowsPerCol"] == want, (w1["rowsPerCol"], want)
    assert [x["kind"] for x in w1["lit"]["ph"]] == ["col"], w1["lit"]
    p1 = out["people1"]
    assert p1["kids"] == ["people"] and p1["col"].startswith("c" if layout == "columns" else "m"), p1
    assert p1["col"] in out["cols1"] and p1["col"] not in out["before"]["cols"], (p1, out["cols1"], out["before"])
    proj = out["before"]["projects"]["col"]
    assert out["w2"]["lit"]["ph"] == [{"before": "projects", "col": proj, "kind": "row"}], out["w2"]
    t2 = out["topics2"]
    assert t2["col"] == proj and t2["kids"][:2] == ["topics", "projects"], t2   # a new row right above Projects
    assert out["w3"]["lit"]["ph"] == [{"before": None, "col": proj, "kind": "row"}], out["w3"]
    p3 = out["people3"]
    assert p3["col"] == proj and p3["kids"][-1] == "people", p3
    assert p1["col"] not in out["cols3"], f"the emptied column is gone: {out['cols3']}"
    w4 = out["w4"]   # the chat takes its whole column along: only the gaps between columns, no row, no edge
    assert w4["rows"] == 0 and w4["edges"] == 0 and [x["kind"] for x in w4["lit"]["ph"]] == ["col"], w4
    assert out["chat4"]["leftmost"] is True, out["chat4"]
    assert out["cols4"][0] == ("center" if layout == "columns" else "chat"), out["cols4"]
    w5, p5 = out["w5"], out["pane5"]   # a tab onto a column, away from the placeholders: at that column's bottom
    assert w5["lit"]["onto"] == proj and w5["lit"]["ph"] == [], w5
    assert p5 and p5["col"] == proj and p5["colKids"][-1] == p5["key"], p5
    assert out["reload"]["people"]["col"] == proj and out["reload"]["topics"]["col"] == proj, out["reload"]


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_the_edge_panels_take_a_dragged_widget_or_tab_one_per_edge(desk, layout):  # noqa: F811
    out = run(desk, "edges", layout)
    e1 = out["e1"]
    assert [t["edge"] for t in e1["targets"]] == ["left", "right", "top", "bottom"] and not any(t["taken"] for t in e1["targets"]), e1
    assert e1["lit"]["edge"] == "left", e1["lit"]
    assert out["edges1"] == {"left": "projects"} and out["projectsOnDesk"] is False, (out["edges1"], out["projectsOnDesk"])
    e2 = out["e2"]
    left = next(t for t in e2["targets"] if t["edge"] == "left")
    assert left["taken"] and "Projects is there" in left["text"], e2["targets"]
    assert e2["lit"]["edge"] == "right", e2["lit"]
    pane = next(iter(out["panes2"]), None)
    assert out["panes2"] == {pane: {"tab": "alpha"}} and out["edges2"] == {"left": "projects", "right": pane}, (out["panes2"], out["edges2"])
    assert "alpha" not in out["strip2"], out["strip2"]
    p = out["panel2"]
    assert p["open"] and p["tab"] == "alpha" and "on it" in p["log"] and p["input"], p
    assert out["e3"]["lit"]["edge"] == "left", out["e3"]   # pointed at, dimmed: it takes nothing
    assert out["edges3"] == out["edges2"] and out["topicsOnDesk"] is True, (out["edges3"], out["topicsOnDesk"])


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_a_tab_dragged_out_is_a_pane_beside_the_chat_and_goes_back(desk, layout):  # noqa: F811
    out = run(desk, "panes", layout)
    assert {"alpha", "waity"} <= set(out["stripBefore"]), out["stripBefore"]
    d = out["drag1"]
    assert d["dragging"] and d["placeholders"] >= 6, d
    assert [x["kind"] for x in d["lit"]["ph"]] == ["col"], f"the gap before the last column is lit: {d['lit']}"
    assert sorted(d["edges"]) == ["bottom", "left", "right", "top"], d["edges"]
    p = out["pane1"]
    assert p and p["input"] and "on it" in p["log"], p
    assert p["title"] == "alpha" and p["colKids"] == [p["key"]], f"a column of its own: {p}"
    assert p["col"].startswith("c" if layout == "columns" else "m"), p["col"]
    assert "alpha" not in out["stripAfter1"], out["stripAfter1"]
    assert out["stored1"] == {p["key"]: {"tab": "alpha"}}, out["stored1"]
    s = out["side"]   # two chats side by side: the chat and the pane, no horizontal overlap, both tall, both with an input box
    assert s["overlapX"] == 0 and s["chat"]["h"] > 300 and s["pane"]["h"] > 300 and s["inputs"] == 2, s
    p2 = out["pane2"]
    assert out["drag2"]["lit"]["ph"] == [{"before": None, "col": p["col"], "kind": "row"}], out["drag2"]
    assert p2 and p2["col"] == p["col"] and p2["colKids"] == [p["key"], p2["key"]], p2
    assert p2["card"] and out["pinnedWaity"] is False, "waity's question is in its pane, not pinned over the chat"
    assert {"url": "/api/session/alpha/send", "body": {"text": "hello from the pane"}} in out["sent"], out["sent"]
    r = out["reload"]
    assert r["alpha"]["col"] == p["col"] and r["waity"]["col"] == p["col"] and "alpha" not in r["strip"], r
    assert out["drag3"]["lit"]["strip"] is True, out["drag3"]
    b = out["back"]
    assert b["pane"] is None and "alpha" in b["strip"] and b["active"] == "alpha", b
    assert list(b["stored"].values()) == [{"tab": "waity"}], b["stored"]
    dk = out["dock"]
    assert out["siteButton"] and dk["pane"] and dk["pane"]["slot"] and not dk["siteInStrip"], dk
    for snap in (dk, out["dockResized"]):   # the Chrome window is placed on the pane's slot, and follows it
        sh, sl = snap["lastShow"], snap["pane"]["slot"]
        assert sh and all(abs(sh["slot"][k] - sl[k]) <= 1 for k in ("left", "top", "width", "height")), (sh, sl)
    assert out["dockResized"]["lastShow"]["slot"] != dk["lastShow"]["slot"], "a resize moved the slot, and the window with it"
