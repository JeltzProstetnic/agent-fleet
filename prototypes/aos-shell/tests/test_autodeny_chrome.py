"""CFG-1768 in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The user 2026-12-25 16:3x: "afos commands
must be on same level as direct console commands" — and what Claude Code shows of an auto-mode refusal in its console shows in AFOS
too. Measured by tests/autodeny.check.mjs, the Coordinator's session made to run a turn with the refusal on its screen in the page's
own polls: the chat ends in the refusal's line under the working dots, the console shows it right above the status line after the
working line, both go when the refusal goes; at the composed approval prompt the card shows the tool, the call, the reason and the
console's own options, and a click posts that option's number. No real session or file of the user's is touched."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
LABEL = "bash blocked by auto mode · /permissions · Auto mode: [Destructive or Unwanted Act…"


def test_the_refusal_is_a_line_in_chat_and_console_and_the_approval_prompt_a_card_whose_click_picks_the_option(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "autodeny.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    assert out["errors"] == [], out["errors"]
    c = out["chat"]
    assert out["chatOnMs"] is not None and c["shown"] and c["last"] and c["dots"] and c["afterDots"], c
    assert c["label"] == LABEL and c["role"] == "status", c
    k = out["con"]
    assert out["conOnMs"] is not None and k["shown"] and k["count"] == 1 and k["aboveStatus"] and k["busy"] and k["afterBusy"], k
    assert k["label"] == LABEL and k["colour"] == "rgb(227, 193, 59)", k
    o = out["conOff"]
    assert out["conOffMs"] is not None and o["shown"] is False and o["busy"], o
    assert out["chatOffMs"] is not None and out["chatOff"]["shown"] is False and out["chatOff"]["dots"], out["chatOff"]
    card = out["card"]
    assert out["cardMs"] is not None and card, card
    assert card["head"].startswith("cfg-agent-fleet: auto mode blocked a call") and card["tool"] == "Bash" and card["what"] == "rm -rf build/", card
    assert "Destructive or Unwanted Action" in card["reason"], card
    assert card["buttons"] == ["No", "Yes, and don't ask again for commands like this in <base>/proj", "Yes"] or set(card["buttons"]) == {"Yes", "Yes, and don't ask again for commands like this in <base>/proj", "No"}, card["buttons"]
    assert not card["dots"] and not card["deny"], "a question is what he sees: no working line, no refusal line"
    assert len(out["posted"]) == 1 and out["posted"][0]["picks"] == [3], out["posted"]
    assert out["posted"][0].get("expect") == {"shown": "auto-deny", "tool": "Bash", "what": "rm -rf build/"}, ("the click carries the dialog the card was drawn from (F4)", out["posted"])
