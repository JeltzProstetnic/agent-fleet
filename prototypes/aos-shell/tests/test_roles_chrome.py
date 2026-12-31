"""CFG-1715 S2/S3 (CFG-1741; Q-1715-ROLE "Widget ▾ menu") in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test
server. The owner 2026-12-24: "we need a flag for multi chat windows, no a label … new agent windows open in the less crowded chat
tab of any agents tabs". Measured by tests/roles.check.mjs: every widget's ▾ shows its role; until he picks one the browser widget
is the presentation widget; Presentation picked elsewhere moves the flag; a new agent chat opens in the least crowded agents
widget (a tie: the leftmost), never the presentation widget, and the chat is no longer its default."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
MARK = "Presentation widget — documents and programs open here"
PRES, AGENTS =[["presentation", True, False], ["agents", False, True]], [["presentation", False, False], ["agents", True, False]]


def test_each_widgets_menu_sets_its_role_and_new_agent_chats_open_in_the_least_crowded_agents_widget(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "roles.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out)[:4000])
    assert out["errors"] == [], out["errors"]
    assert out["addChat"] == {"ok": True, "id": "chatw-1"} and out["addBrowser"] == {"ok": True, "id": "pane-1"}, (out["addChat"], out["addBrowser"])
    # Q-1715-MARK: the presentation widget's header shows the mark, visible without hovering; it moves with the flag
    assert out["markGuess"] == [["pane-1", MARK, True]], out["markGuess"]
    assert out["markFlag"] == [["chatw-1", MARK, True]], out["markFlag"]
    assert out["guessBrowser"] == PRES and out["guessChatw"] == AGENTS and out["guessChat"] == AGENTS, out
    # the Companion's chat: chatw-1 (left) had no more tabs than the chat (centre, Home and the live sessions' automatic tabs)
    assert 1 <= out["counts"]["chatw"] <= out["counts"]["chat"], out["counts"]
    assert out["companionIn"] == "chatw-1", out["companionIn"]
    assert out["flagState"] == {"presentation": "chatw-1"}, out["flagState"]
    assert out["flagBrowser"] == AGENTS and out["flagChatw"] == PRES, (out["flagBrowser"], out["flagChatw"])
    assert out["designerIn"] == "chat", "the presentation widget is skipped: the only agents widget left is the chat"
