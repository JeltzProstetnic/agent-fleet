"""CFG-1310 (UN-126 — the DEV: "on mobile phones i want afos to show only the main chat widget and the relevant top bar elements,
not the other widgets and not the bottom bar") in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server
(two sessions waiting at a question, so the pinned card is there). Measured by tests/phone.check.mjs at 412×915 (a Pixel 8a):
the chat widget alone, the top bar reduced to the badge, the four panel icons, the team button, the account chip and the moon
(Q-MOBILE-TOP), no taskbar, the tabs in one scrolling row, thumb-sized controls, the pinned card and the console inside the
screen, the team behind its button (Q-1310-TEAM), a panel full screen with a close button, the desk back when the window grows;
and at 2560×1200 (columns and mosaic) nothing changed. ?mobile=1 / ?mobile=0 force either way. No real session is touched."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
KEPT = ("badge", "settings", "home", "performance", "infrastructure", "team", "acct", "moon", "moonMore")
DROPPED = ("brandText", "focus", "label", "acctName", "minimize", "repack", "power")


def _run(desk, scenario, layout="columns", shots=""):
    args = ["node", os.path.join(HERE, "phone.check.mjs"), desk["base"], scenario, layout] + ([shots] if shots else [])
    r = subprocess.run(args, capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:9000])
    assert out["errors"] == [], out["errors"]
    return out


def _desk_as_before(f, layout):
    assert f["phone"] is False
    assert set(f["areas"]) >= {"chat", "projects", "people"}, f["areas"]
    if layout == "columns":
        assert f["cols"] == {"left": True, "center": True, "right": True} and f["mosaicShown"] is False, f
    else:
        assert f["mosaicShown"] is True, f
    assert f["taskbar"] == "flex" and f["teamStrip"] == 1, (f["taskbar"], f["teamStrip"])
    b = f["bar"]
    for k in KEPT + DROPPED:
        if k == "focus":
            assert b[k] and b[k]["disp"] != "none", (k, b[k])   # the task pills' row is laid out (empty here: the test fleet runs no long task)
        elif k != "team":
            assert b[k] and b[k]["shown"], (k, b[k])   # on the desk everything in the bar is there, labels and window buttons included
    assert b["team"]["shown"] is False, "the team button is the phone's"
    assert f["sendText"] == "Send" and f["chatHead"] == "flex"
    assert f["badgeExpanded"] is False, "with the team strip in sight the badge is the one dot, as before"


def test_the_phone_shows_the_chat_and_the_relevant_top_bar_only(desk):  # noqa: F811
    shots = "/tmp/claude-1000"
    os.makedirs(shots, exist_ok=True)
    out = _run(desk, "phone", "columns", shots)
    f = out["first"]
    assert f["phone"] is True and f["vw"] == 412
    # UN-126: the main chat widget only — no other widget, no mosaic, no taskbar; the team strip is not in the chat (Q-1310-TEAM)
    assert f["areas"] == ["chat"], f["areas"]
    assert f["cols"] == {"left": False, "center": True, "right": False} and f["mosaicShown"] is False, f["cols"]
    assert f["taskbar"] == "none" and f["teamStrip"] == 0, (f["taskbar"], f["teamStrip"])
    assert f["docOverflowX"] <= 0 and f["barFits"] is True, (f["docOverflowX"], f["bar"])
    # Q-MOBILE-TOP: the badge, the four panel icons, the team button, the account chip and the moon stay; the labels, the task
    # pills, the account's name and the window buttons go
    b = f["bar"]
    for k in KEPT:
        assert b[k] and b[k]["shown"], (k, b[k])
    for k in DROPPED:
        assert b[k] is None or b[k]["shown"] is False, (k, b[k])
    # the team is not in sight on the phone, so the badge takes its no-team default: the logo with every session's dots (CFG-1289)
    assert f["badgeExpanded"] is True and f["badgeInBar"] is True, (f["badgeExpanded"], f["badgeInBar"])
    for k in ("settings", "home", "performance", "infrastructure", "team", "acct", "moon"):
        assert b[k]["h"] >= 44 and b[k]["w"] >= 32, (k, b[k])   # thumb-high; the icons are narrower than square
    # the panel icons in the desk's order (CFG-1402, the DEV: "home should be first, then infrastructure, then performance, then
    # jobs and then settings"; the Jobs are not on the phone)
    assert b["badge"]["l"] < b["home"]["l"] < b["infrastructure"]["l"] < b["performance"]["l"] < b["settings"]["l"] < b["team"]["l"] \
        < b["acct"]["l"] < b["moon"]["l"], b
    # thumbs: the input and every button of the chat bar at least 44 px; the Send button an icon
    c = f["chatbar"]
    for k in ("input", "attach", "mic", "send"):
        assert c[k] and c[k]["shown"] and c[k]["h"] >= 44, (k, c[k])
    for k in ("attach", "mic", "send"):
        assert c[k]["w"] >= 44, (k, c[k])
    assert c["attachMore"]["w"] >= 24 and c["micMore"]["w"] >= 24, c
    assert c["input"]["w"] >= 140, c["input"]
    assert c["send"]["r"] <= 412 and c["input"]["l"] >= 0, c
    assert f["chatHead"] == "none", "the widget's header row gives its height to the chat"
    # the tabs: one row that scrolls sideways, each tab thumb-high
    t = out["tabs"]
    assert t["tabs"] == 4 and t["oneRow"] is True and t["overflowX"] == "auto" and t["active"] == "cfg-agent-fleet", t
    assert all(h >= 40 for h in t["heights"]), t["heights"]
    # the pinned question card (CFG-1329) takes the chat's width and stays inside the screen; its options stack
    q = out["qpin"]
    assert q["shown"] and q["title"] == "waity2 asks", q
    assert abs(q["block"]["l"] - q["chat"]["l"]) <= 2 and abs(q["block"]["r"] - q["chat"]["r"]) <= 2, q
    assert q["card"]["r"] <= 412 and q["card"]["l"] >= 0 and q["bodyDir"] == "column", q
    assert q["sendH"] >= 40 and q["optH"] >= 36, q
    # Q-1310-TEAM: the team opens from its button as an overlay inside the screen; a tap on a face is a tap on the strip
    # (she is heard) and closes it; Escape closes it; a tap outside closes it; the button toggles
    o = out["teamOpen"]
    assert o["open"] is True and o["mode"] == "team" and o["faces"] >= 2 and o["wrap"] == "wrap", o
    assert o["l"] >= 0 and o["r"] <= 412 and o["t"] >= 52 and o["b"] <= 915 and o["menuFits"] is True and 56 <= o["faceW"] <= 110, o
    a = out["teamAfterTap"]
    assert a["open"] is False and a["voiceCalls"] >= 1 and a["tapped"], a
    assert out["teamReopen"]["open"] is True and out["teamAfterEscape"]["open"] is False, (out["teamReopen"], out["teamAfterEscape"])
    assert out["teamAfterOutside"]["open"] is False and out["teamToggle"]["open"] is False, (out["teamAfterOutside"], out["teamToggle"])
    # a panel: full screen under the bar, everything inside the screen, a thumb-sized close button on top of it that closes it
    p = out["panel"]
    assert p["open"] and p["on"] == "settings" and p["l"] <= 0 and p["r"] >= 412 and p["t"] <= 52 and p["b"] >= 915 and p["inside"], p
    x = p["x"]
    assert x and x["shown"] and x["w"] >= 44 and x["h"] >= 44 and x["r"] <= 412 and x["b"] <= 915 and int(x["z"]) > int(x["pz"]), x
    pc = out["panelClosed"]
    assert pc["open"] is False and pc["on"] is None and pc["x"]["shown"] is False, pc
    ap = out["acctPanel"]
    assert ap["open"] and ap["l"] <= 0 and ap["r"] >= 412 and ap["x"]["shown"], ap
    # the console at phone width: inside the screen
    k = out["console"]
    assert k["lines"] >= 2 and k["r"] <= 412 and k["docOverflowX"] <= 0, k
    # the window grows: the desk is back, every column and the taskbar; shrunk again: the phone
    _desk_as_before(out["grown"], "columns")
    assert out["grown"]["vw"] >= 1280   # under mobile emulation the browser zooms out to the desk's width, so innerWidth follows the content
    assert out["shrunk"] == {"phone": True, "areas": ["chat"]}, out["shrunk"]
    for n in ("chat", "team", "panel"):
        assert os.path.getsize(os.path.join(shots, f"cfg1310-phone-{n}.png")) > 1000


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_the_desk_is_unchanged_at_desktop_width(desk, layout):  # noqa: F811
    out = _run(desk, "desk", layout)
    _desk_as_before(out["first"], layout)
    # the desk inside the window: the right column (What's next) reached 26 px past 2560 until each column could shrink
    # below its content's unbreakable width (CFG-1340, tests/test_deskfit_chrome.py)
    assert out["first"]["docOverflowX"] <= 0, out["first"]["pastRight"]
    assert out["panel"]["w"] == 560 and out["panel"]["xShown"] is False, out["panel"]
    assert out["teamBtnOpens"] == "none"


def test_the_override_forces_either_layout(desk):  # noqa: F811
    on = _run(desk, "force-on")["first"]
    assert on["phone"] is True and on["vw"] == 2560 and on["areas"] == ["chat"] and on["taskbar"] == "none" and on["bar"]["team"]["shown"], on
    # a phone with ?mobile=0: the desk's columns (the browser zooms out to the desk's width, as a phone does with any desk page)
    off = _run(desk, "force-off")["first"]
    assert off["phone"] is False and off["cols"] == {"left": True, "center": True, "right": True}, off
    assert off["taskbar"] == "flex" and off["bar"]["power"]["shown"] is True and off["bar"]["team"]["shown"] is False, off
