"""CFG-1357 in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The user 2026-12-11, verbatim: "the
noprmal chat view is still missing its settings menu"; Q-1324-BUILDER 2026-12-08: "1 plus settings for chat window Styling later."
Measured by tests/chatlook.check.mjs: in the chat view the gear beside chat | console is the chat's (the console's only in the
console view); its controls set the messages' text size, his bubbles, the replies' bubbles and the background — this device's
own (localStorage "aos.chat", CFG-1362's rule); a chat widget's chat view looks the same; a console view has none of it; a reload
keeps it; Settings › Chat shows the same values; its reset is today's look again."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def test_the_chat_view_has_its_own_settings_gear(desk):  # noqa: F811
    shot = os.environ.get("CFG1357_SHOT") or str(desk["tmp"] / "chatlook.png")
    r = subprocess.run(["node", os.path.join(HERE, "chatlook.check.mjs"), desk["base"], shot], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    assert out["errors"] == [], out["errors"]
    d = out["default"]
    print("today's look:", d)
    assert (d["size"], d["meBg"], d["aiBg"], d["bg"]) == ("14px", "rgb(43, 58, 82)", "rgb(28, 35, 48)", "rgba(0, 0, 0, 0)"), f"untouched: as before: {d}"
    assert out["gears"] == {"chat": True, "console": False}, out["gears"]
    p = out["popover"]
    assert p["head"] == "Chat" and p["controls"] == ["size", "me", "meBg", "ai", "aiBg", "bg", "opacity"], p
    assert p["values"] == {"size": "14", "me": "#e8ecf2", "meBg": "#2b3a52", "ai": "#e8ecf2", "aiBg": "#1c2330", "bg": "#0e1116", "opacity": "0"}, p["values"]
    assert p["reset"] is True and "14 px" in p["note"], p
    a = out["applied"]
    print("applied:", a["chat"], "device:", a["device"])
    # the reply here is the Coordinator persona's ("**Coordinator** — on it."): her own text colour (CFG-1396, Settings › Personas)
    # stays hers — the chat's replies' text colour is set on the log and is what a reply without colours of its own takes
    assert a["chat"] == {"size": "18px", "meBg": "rgb(255, 209, 102)", "me": "rgb(0, 0, 0)", "aiSize": "18px", "aiBg": "rgb(255, 255, 255)",
                         "ai": d["ai"], "aiVar": "#111111", "aiPc": "coordinator", "bg": "rgb(32, 48, 64)", "look": True}, a["chat"]
    assert out["plainReply"] == {"pc": None, "color": "rgb(17, 17, 17)", "bg": "rgb(255, 255, 255)"}, out["plainReply"]
    assert a["opacityShown"] == "100", "a background colour picked over the see-through default comes in opaque"
    assert a["device"] == {"size": 18, "me": "#000000", "meBg": "#ffd166", "ai": "#111111", "aiBg": "#ffffff", "bg": "#203040", "opacity": 1}, a["device"]
    assert a["stillOpen"] is True
    w = out["widget"]
    assert w and w["aiBg"] == "rgb(255, 255, 255)" and w["size"] == "18px" and w["look"], f"a chat widget's chat view looks the same: {w}"
    c = out["console"]
    assert c["gears"] == {"chat": False, "console": True} and c["look"] is False and c["bg"] == "rgba(0, 0, 0, 0)", c
    assert out["reload"] == a["chat"], f"kept on this device over a reload: {out['reload']}"
    s = out["settings"]
    assert s["head"] == "Chat" and s["values"] == {"size": "18", "me": "#000000", "meBg": "#ffd166", "ai": "#111111", "aiBg": "#ffffff", "bg": "#203040", "opacity": "100"}, s
    rs = out["reset"]
    assert rs["chat"] == d and rs["device"] == {"size": None, "me": None, "meBg": None, "ai": None, "aiBg": None, "bg": None, "opacity": None}, rs
