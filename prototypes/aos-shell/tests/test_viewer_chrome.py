"""The Z8 browser's viewer in a real headless Chrome (CFG-1302 S3, design §2.3–2.4; tests/viewer.check.mjs) on the websend desk
(test_websend_chrome's fixture). The server's dock mirror is given a paired Z8 browser with two tabs; the page's verbs to it and its
stream socket are recorded — no neko, no extension runs. Website buttons with a Z8 chip and the hands' stop mark; a click: op show
and the viewer's video; the stream asks for its offer; another chat tab ends the stream; "Z8 +"; the user's switch (Q-1302-3)."""
import json
import os
import subprocess

from test_websend_chrome import desk, pytestmark  # noqa: F401 — the fixture and the Chrome skip, shared

HERE = os.path.dirname(os.path.abspath(__file__))


def test_cfg1302_s3_the_z8_browser_in_the_chat_buttons_viewer_stream_and_the_switch(desk):
    r = subprocess.run(["node", os.path.join(HERE, "viewer.check.mjs"), desk["base"], desk["coord"]], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    assert out["buttons"] == [["21", "Z8", "WhatsApp", False, None, True], ["22", "Z8", "Gmail", True, "22", True]], out["buttons"]
    assert out["add"] == "Z8 +"
    assert out["switch"] == ["pc", "new: PC"], "at the PC new websites open in his Chrome until he switches (Q-1302-3 a)"
    assert out["show"] == [{"browser": "z8", "op": "show", "tab": 22}], out["show"]
    assert out["active"] == "web:z8"
    assert out["video"] and out["video"]["w"] > 400 and out["video"]["h"] > 200, out["video"]
    assert out["stream"]["made"] == 1 and out["stream"]["url"].endswith("/browser/ws")
    assert out["stream"]["first"] == {"event": "signal/request", "payload": {"video": {}, "audio": {}}}
    assert out["input"][0] == "web:z8" and "Z8 browser" in out["input"][1]
    assert out["after_other_tab"]["closed"] == 1 and out["after_other_tab"]["client"] is False
    assert out["blank"] == {"browser": "z8", "op": "open", "blank": True} and out["blank_active"] == "web:z8"
    assert out["switched"] == ["z8", "z8"]
    assert out["site_z8"] == [["z8", "https://example.org/"]], out["site_z8"]
    assert out["site_pc"] == [["pc", "https://example.net/"]], out["site_pc"]
    assert out["more"] and out["more"].startswith("+"), out.get("more")
    assert "Z8 · WhatsApp" in out["menu"], out["menu"]
    assert out["menu_show"] == [{"browser": "z8", "op": "show", "tab": 21}], out["menu_show"]
