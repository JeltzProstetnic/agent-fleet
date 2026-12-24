"""CFG-1720 in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. Q-HOME-DRAG "Home moves freely": Home
drags like any session; wherever Home is, a closed tab falls back to it; a chat left with no tabs shows an empty 'drop a tab here'
state. Measured by tests/homedrag.check.mjs: Home dropped onto Chat 2 is its tab and leaves the main chat's row; the main chat with
nothing left shows that state; Home's input there writes to the Coordinator (/api/chat); a tab closed there falls back to Home; a
reload keeps it; dragged back onto the main chat it is the main chat's again."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def test_home_moves_into_a_chat_widget_and_back_like_any_session(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "homedrag.check.mjs"), desk["base"], "columns"], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:12000])
    assert out["errors"] == [], out["errors"]
    assert "fatal" not in out, (out.get("fatal"), out.get("toast"))
    c = out["coord"]
    assert out["before"]["strip"][0] == c and out["before"]["widgets"] == [], out["before"]
    # 1. Chat 2 holds alpha
    key = out["out1"]["widgets"][0]["key"]
    assert out["out1"]["widgets"][0]["tabs"] == ["alpha"], out["out1"]
    # 2. Home dropped onto Chat 2: its tab, shown there, out of the main chat's row; the main chat shows another of its tabs
    h = out["home2"]
    assert out["drag2"].get("error") is None and out["drag2"]["shown"]["onto"] == key, out["drag2"]
    w = next(x for x in h["widgets"] if x["key"] == key)
    assert w["tabs"] == ["alpha", c] and w["on"] == c, w
    assert w["input"] == "Write to the Coordinator", w
    assert w["homeX"], "Home's × in a chat widget (it leaves the widget, back to the main chat)"
    assert c not in h["strip"] and h["main"]["active"] != c, h
    assert h["stored"][key]["tabs"] == ["alpha", c], h["stored"]
    # 3. nothing left in the main chat: its empty state, no input box; its row is still there to drop onto
    e = out["empty3"]
    assert e["strip"] == [] and e["main"]["active"] is None and not e["main"]["input"], e
    assert e["main"]["empty"] and "drop a tab here" in e["main"]["empty"].lower(), e["main"]
    # 4. Home's input in Chat 2 writes to the Coordinator, as the main chat's
    assert out["send4"]["chats"] == ["hello from chat 2"], out["send4"]
    # 5. a tab closed in Chat 2 falls back to Home there
    assert out["shown5"] == "waity", out["shown5"]
    w5 = next(x for x in out["closed5"]["widgets"] if x["key"] == key)
    assert "waity" not in w5["tabs"] and w5["on"] == c, w5
    # 6. a reload keeps Home in Chat 2
    w6 = next(x for x in out["reload6"]["widgets"] if x["key"] == key)
    assert c in w6["tabs"] and w6["on"] == c and c not in out["reload6"]["strip"], out["reload6"]
    # 7. dragged back onto the main chat: the main chat's own again, in front, gone from Chat 2
    b = out["back7"]
    assert out["drag7"].get("error") is None and out["drag7"]["shown"]["strip"], out["drag7"]
    assert b["strip"][0] == c and b["main"]["active"] == c and b["main"]["input"], b
    assert all(c not in x["tabs"] for x in b["widgets"]), b["widgets"]
