"""CFG-1450 in a real headless Chrome (tests/tabfocus.check.mjs) on the websend desk (test_websend_chrome's fixture: sessions
cfg-agent-fleet and waity, one docked browser window in the server's mirror, the persona companion; the fleet client a stub).
The user, verbatim: "click on a chat tab button or any tab with a llm inputbox should not only bring that tab to the front but
also put the cursor (focus) to the inputbox." A session's tab, Home, the docked browser's website button and a persona chat's tab,
each clicked with the mouse: that tab in front and its own input box focused, the caret at the end of what he had typed there."""
import json
import os
import subprocess

from test_websend_chrome import desk, pytestmark  # noqa: F401 — the fixture and the Chrome skip, shared

HERE = os.path.dirname(os.path.abspath(__file__))


def test_cfg1450_a_tab_clicked_comes_to_the_front_with_its_input_box_focused(desk):
    r = subprocess.run(["node", os.path.join(HERE, "tabfocus.check.mjs"), desk["base"], desk["coord"]], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    coord = desk["coord"]
    assert out["session"] == {"tab": "waity", "id": "chat-in", "draft": "waity", "caret": [0, 0, 0]}, out["session"]
    assert out["home"]["tab"] == coord and out["home"]["id"] == "chat-in" and out["home"]["draft"] == coord, out["home"]
    n = len("half a line")
    assert out["back"] == {"tab": "waity", "id": "chat-in", "draft": "waity", "caret": [n, n, n]}, out["back"]   # his words kept, the caret after them
    assert out["site"]["tab"] == "web:dock" and out["site"]["id"] == "chat-in" and out["site"]["draft"] == "web:dock", out["site"]
    assert out["persona"] == {"tab": "persona:companion", "id": "chat-in", "draft": "persona:companion", "caret": [0, 0, 0]}, out["persona"]
