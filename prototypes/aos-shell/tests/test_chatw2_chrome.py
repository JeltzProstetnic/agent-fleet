"""CFG-1494 in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The owner 2026-12-13: the second chat
had no title line and no way to add tabs (further chats or websites), and a chat dragged into it split the widget in two;
2026-12-16: a second fully functional chat window. Measured by
tests/chatw2.check.mjs on the Columns desk and on the mosaic: a tab dragged out of the chat is a chat widget (CFG-1455) with its
title line, its tab row and its "+"; a tab dropped onto a chat widget becomes its tab (no second widget, nothing split); its tabs
can be dragged back onto the chat or out onto the desk; its ✕ gives its tabs back. Screenshots land where the caller says
(CFG1494_SHOTS, default the repository's gitignored tmp/)."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SHOTS = os.path.abspath(os.environ.get("CFG1494_SHOTS") or os.path.join(HERE, "..", "..", "..", "tmp"))


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_a_tab_dragged_out_is_a_second_chat_widget_like_the_first_and_a_tab_dropped_on_it_is_its_tab(desk, layout):  # noqa: F811
    os.makedirs(SHOTS, exist_ok=True)
    r = subprocess.run(["node", os.path.join(HERE, "chatw2.check.mjs"), desk["base"], layout, SHOTS], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:12000])
    assert out["errors"] == [], out["errors"]
    assert "fatal" not in out, (out.get("fatal"), out.get("toast"))
    assert {"alpha", "waity"} <= set(out["before"]["strip"]) and out["before"]["widgets"] == [], out["before"]
    # 1. the dragged-out tab: a chat widget — "Chat 2" on its title line, a tab row with alpha, a "+", its log and input; no pane
    o = out["out1"]
    assert out["drag1"]["error"] is None, out["drag1"]
    assert len(o["widgets"]) == 1 and o["panes"] == [] and o["stored"]["panes"] == {}, o
    w = o["widgets"][0]
    assert w["title"] == "Chat 2" and w["tabs"] == ["alpha"] and w["on"] == "alpha" and w["add"] and w["x"], w
    assert w["input"] and "on it" in (w["log"] or "") and w["colKids"] == [w["key"]], f"a column of its own: {w}"
    assert "alpha" not in o["strip"] and o["stored"]["chatw"] == {w["key"]: {"tabs": ["alpha"], "active": "alpha", "view": "chat"}}, o
    # 2. a tab dropped onto the widget is its tab: the widget lit as the target, still ONE widget in that column, nothing split
    d2 = out["drag2"]
    assert d2["error"] is None and d2["lit"]["onto"] == w["key"] and d2["lit"]["ph"] == [], d2
    o = out["onto2"]
    assert len(o["widgets"]) == 1 and o["panes"] == [], o
    w2 = o["widgets"][0]
    assert w2["key"] == w["key"] and w2["tabs"] == ["alpha", "waity"] and w2["on"] == "waity" and w2["card"], w2
    assert w2["colKids"] == [w["key"]], f"nothing split: {w2['colKids']}"
    assert "waity" not in o["strip"] and o["stored"]["chatw"][w["key"]]["tabs"] == ["alpha", "waity"], o
    # 3. its "+" opens the chat's own New tab menu: Website, Office document, Project session…
    assert out["menu3"] and {"website", "office", "session"} <= set(out["menu3"]), out["menu3"]
    # 4. a reload keeps it
    o = out["reload4"]
    assert len(o["widgets"]) == 1 and o["widgets"][0]["tabs"] == ["alpha", "waity"] and o["widgets"][0]["title"] == "Chat 2", o
    # 5. a tab dragged out of the widget onto the chat is the chat's again, in front
    assert out["drag5"]["error"] is None and out["drag5"]["lit"]["strip"] is True, out["drag5"]
    o = out["back5"]
    assert o["widgets"][0]["tabs"] == ["alpha"] and "waity" in o["strip"] and o["active"] == "waity", o
    # 6. a tab dragged out of the widget onto another column is a second chat widget there; the first stays, empty
    assert out["drag6"]["error"] is None, out["drag6"]
    o = out["second6"]
    assert len(o["widgets"]) == 2 and o["panes"] == [], o
    first = next(x for x in o["widgets"] if x["key"] == w["key"])
    second = next(x for x in o["widgets"] if x["key"] != w["key"])
    assert first["tabs"] == [] and first["empty"] and first["add"], first
    assert second["title"] == "Chat 3" and second["tabs"] == ["alpha"] and second["col"] == out["drag6"]["projCol"] and second["colKids"][-1] == second["key"], second
    # 7. ✕ closes like a tab's × (Q-1494-X "Ask + end, like a tab"): the empty one closes at once, an empty widget keeps its place; the one
    # holding alpha asks the tab's own question — No keeps it, Yes ends alpha (mocked) and closes the widget; alpha does NOT go back
    # into the chat's row
    a = out["closed7a"]
    assert a["dialog"] is None and [x["key"] for x in a["widgets"]] == [second["key"]] and a["stored"]["chatw"].keys() == {second["key"]}, a
    ask = out["ask7b"]
    assert ask["dialog"] and ask["dialog"]["text"] == "Do you want to end this session?" and ask["ended"] == [], ask
    n = out["no7b"]
    assert n["dialog"] is None and [x["key"] for x in n["widgets"]] == [second["key"]] and n["widgets"][0]["tabs"] == ["alpha"] and n["ended"] == [], n
    b = out["closed7b"]
    assert b["ended"] == ["/api/session/alpha/end"] and b["dialog"] is None, b["ended"]
    assert b["widgets"] == [] and b["stored"]["chatw"] == {} and "alpha" not in b["strip"] and b["active"] != "alpha", b
    assert len(out["empties7"]) >= 1, out["empties7"]
    # 8. CFG-1673: the Home (Coordinator) tab drags like any other — dragged out, a chat widget holds it
    h = out["home8"]
    assert h["error"] is None and any(h["coord"] in x["tabs"] for x in h["widgets"]), h
