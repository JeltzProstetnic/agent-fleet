"""CFG-1715 (UN-140) in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The user 2026-12-23: "the plus
in the browser widget must offer the same items as the plus in the chat widgets, meaning probably a full merge/unification of the
chat and web widgets". Measured by tests/plusmenu.check.mjs: the browser widget's "+" lists the chat widget's items; its Website
opens there as before; a session picked in it makes it a chat widget in its place showing that session; a chat widget's Website
opens a website tab in it. No Chrome window is docked: the page's opens are caught in the check."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
ITEMS = ["dm-hd", "website", "office", "office-kinds", "session", "newtab-person", "newtab-mixed", "scratchpad"]


def test_the_browser_widgets_plus_is_the_chat_widgets_and_a_session_opened_there_makes_it_a_chat_widget(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "plusmenu.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out)[:6000])
    assert out["errors"] == [], out["errors"]
    assert out["addBrowser"] == {"ok": True, "id": "pane-1"} and out["addChat"] == {"ok": True, "id": "chatw-1"}, (out["addBrowser"], out["addChat"])
    # the same items, in the same order, in every "+"
    assert out["chatwItems"] == ITEMS, out["chatwItems"]
    assert out["browserItems"] == out["chatwItems"], (out["browserItems"], out["chatwItems"])
    assert out["chatItems"] == out["chatwItems"], out["chatItems"]
    # Website in the browser widget: a website there, as before — it stays a browser widget
    w = out["website"]
    assert w["place"] == "pane-1" and w["blank"] is True and w["stillBrowser"] is True and w["panes"] == {"pane-1": {"tab": "web:dock"}}, w
    # a session in the browser widget: a chat widget in its very place, alpha shown, the caret in its box, no question asked
    s, cid = out["session"], out["cid"]
    assert cid == "chatw-2", cid
    assert s["browserGone"] is True and s["panes"] == {}, s
    assert s["rec"]["tabs"] == ["alpha"] and s["rec"]["active"] == "alpha", s["rec"]
    assert out["beforeSide"] == "c1" and s["side"] == "c1", (out["beforeSide"], s["side"])
    assert abs(out["after"]["left"] - out["before"]["left"]) <= 4 and abs(out["after"]["width"] - out["before"]["width"]) <= 4, (out["before"], out["after"])
    assert s["tabs"] == ["*alpha"] and s["hasPlus"] is True and s["focused"] is True and s["asked"] is True, s
    assert out["alphaLog"] is True
    assert out["items2"] == ITEMS, out["items2"]
    # Website in a chat widget: a website tab there, its browser slot shown
    web = out["web"]
    assert web["place"] == "chatw-1" and web["active"] == "web:dock" and web["slot"] is True, web
