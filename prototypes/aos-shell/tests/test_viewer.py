"""The Z8 browser's viewer on the server (CFG-1302 S3, design §2.2–2.4; aos/viewer.py): the Z8 browser is paired as `z8` (viewer
mode) and its tabs — the mirror its extension sends as dock.tabs — are the AFOS page's website buttons with a Z8 chip; the page's
verbs (POST /api/dock with browser "z8": open, show, close) are relayed to THAT browser's extension and never to the PC's docked
windows; a line typed under the viewer names the Z8 browser's tab. The extension is a fake speaking the hands protocol
(test_hands_broker.FakeExtension); the PC's docked browser keeps its own door exactly as before."""
import json
import os
import threading
import time
import urllib.error
import urllib.request

import pytest

import server
from aos import viewer
from test_hands_broker import FakeExtension, Z8_ORIGIN, _pairing, afos  # noqa: F401  (afos: the fixture, a test server)

GEO = {"slot": {"left": 1700.5, "top": 160.25, "width": 1700, "height": 900}, "inner": {"width": 5120, "height": 1310}, "at": {"x": -8, "y": -8}}


def _post(port, path, body, origin=None):
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json", **({"Origin": origin} if origin else {})})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def _get(port, path):
    with urllib.request.urlopen(f"http://127.0.0.1:{port}{path}", timeout=10) as r:
        return json.loads(r.read())


def _wait(fn, n=60):
    for _ in range(n):
        if fn():
            return True
        time.sleep(0.05)
    return False


class FakeHands:
    """The broker's side the viewer uses: relay(dock.*, browser) → the extension's answer; connected(browser); stops(browser)."""

    def __init__(self, answers=None, paired=True):
        self.sent, self.answers, self.paired_, self.on_viewer, self.stopped = [], list(answers or []), paired, None, []

    def connected(self, browser="pc"):
        return self.paired_ if browser == "z8" else False

    def relay(self, body, browser="pc"):
        self.sent.append((browser, body))
        return self.answers.pop(0) if self.answers else {"ok": True}

    def stops(self, browser="pc"):
        return list(self.stopped) if browser == "z8" else []


# ---- the viewer alone --------------------------------------------------------------------------------------------------------

def test_the_viewer_mirrors_the_z8_browsers_tabs_flat_and_knows_the_one_in_front():
    h = FakeHands()
    v = viewer.Viewer(h)
    assert h.on_viewer == v.event, "the broker's Z8 listener is the viewer's"
    assert v.view() == {"tabs": [], "active": None, "paired": True, "stopped": [], "mode": "viewer"}
    v.event({"type": "event", "event": "dock.tabs", "windows": [
        {"id": 7, "tabs": [{"id": 70, "url": "https://web.whatsapp.com/", "title": "WhatsApp", "active": False},
                           {"id": 71, "url": "https://mail.google.com/mail/u/0/#inbox", "title": "Inbox – Gmail", "active": True}]},
        {"id": 8, "tabs": [{"id": 80, "url": "chrome://newtab/", "title": "New Tab", "active": True}]}], "current": 7})
    view = v.view()
    assert [(t["id"], t["url"], t["title"], t["active"], t["window"]) for t in view["tabs"]] == [
        (70, "https://web.whatsapp.com/", "WhatsApp", False, 7), (71, "https://mail.google.com/mail/u/0/", "Inbox – Gmail", True, 7),
        (80, "", "New Tab", True, 8)], "every tab of every window, the #fragment dropped, his new-tab page as an empty address"
    assert view["active"] == 71, "the active tab of the window in front (current)"
    v.event({"type": "event", "event": "dock.tabs", "windows": [{"id": 8, "tabs": [{"id": 80, "url": "chrome://newtab/", "title": "New Tab", "active": True}]}]})
    assert v.view()["active"] == 80 and len(v.view()["tabs"]) == 1, "no current named: the first window's active tab"
    v.event({"type": "event", "event": "dock.tabs", "windows": []})
    assert v.view()["tabs"] == [] and v.view()["active"] is None
    v.event({"type": "event", "event": "dock.snap", "from": {}})   # not the viewer's business
    v.event("nonsense")
    v.event({"type": "event", "event": "dock.tabs", "windows": [{"id": "x", "tabs": "y"}, {"id": 9, "tabs": [{"id": "no"}, {"id": 90, "url": 5, "title": None, "active": "yes"}]}]})
    assert [(t["id"], t["url"], t["title"], t["active"]) for t in v.view()["tabs"]] == [(90, "", "", False)], "odd shapes are dropped or made harmless"


def test_the_viewers_verbs_are_relayed_to_the_z8_browser_only():
    h = FakeHands(answers=[{"ok": True, "created": True, "tab": 77, "window": 7}, {"ok": True}, {"ok": True, "created": True, "tab": 78, "window": 7}])
    v = viewer.Viewer(h)
    assert v.op({"op": "open", "url": "https://web.whatsapp.com/"}) == (200, {"ok": True, "created": True, "tab": 77})
    assert v.op({"op": "show", "tab": 77}) == (200, {"ok": True})
    assert v.op({"op": "open", "url": ""}) == (200, {"ok": True, "created": True, "tab": 78}), "'+': his new-tab page, where he types the address himself (design §2.3)"
    assert v.op({"op": "close", "tabs": [77, 78]}) == (200, {"ok": True})
    assert [b for b, _ in h.sent] == ["z8"] * 4, "never the PC's docked windows"
    assert [m for _, m in h.sent] == [{"cmd": "dock.show", "open": "https://web.whatsapp.com/"}, {"cmd": "dock.show", "tab": 77},
                                      {"cmd": "dock.show", "open": ""}, {"cmd": "dock.close", "tabs": [77, 78]}], "no slot, no geometry: the viewer is the screen"
    assert v.op({"op": "open", "url": "javascript:alert(1)"}) == (400, {"ok": False, "error": "an http(s) address, please"})
    assert v.op({"op": "show", "tab": "x"})[0] == 400 and v.op({"op": "close", "tabs": []})[0] == 400 and v.op({"op": "hide"})[0] == 200
    assert v.op({"op": "fly"})[0] == 400 and v.op("x")[0] == 400
    off = viewer.Viewer(FakeHands(paired=False))
    st, r = off.op({"op": "open", "url": "https://a.example/"})
    assert st == 200 and r["ok"] is False and "Z8 browser" in r["error"], r
    assert off.view()["paired"] is False


def test_a_line_typed_under_the_viewer_names_the_z8_browsers_tab_by_its_address():
    v = viewer.Viewer(FakeHands())
    v.event({"type": "event", "event": "dock.tabs", "windows": [{"id": 7, "tabs": [
        {"id": 70, "url": "https://web.whatsapp.com/", "title": "WhatsApp", "active": True},
        {"id": 71, "url": "https://x.example/a[1]?q=\"b\"", "title": "odd", "active": False},
        {"id": 72, "url": "chrome://newtab/", "title": "New Tab", "active": False}]}]})
    assert v.page_line({"ztab": 70}) == "[AFOS: he is looking at https://web.whatsapp.com/ (the Z8 browser's tab 70 — the hands act there: tools/hands.py --browser z8 read 70)]"
    assert v.page_line({"ztab": 71}) == "[AFOS: he is looking at https://x.example/a%5B1%5D?q=%22b%22 (the Z8 browser's tab 71 — the hands act there: tools/hands.py --browser z8 read 71)]"
    assert v.page_line({"ztab": 72}) == "[AFOS: he is looking at his new-tab page in the Z8 browser (the Z8 browser's tab 72 — the hands act there: tools/hands.py --browser z8 read 72)]"
    for page in ({"ztab": 99}, {"ztab": "70"}, {"tab": 70}, {"ztab": True}, "x", None):
        assert v.page_line(page) is None, page
    assert "odd" not in v.page_line({"ztab": 71}), "never the title (CFG-1441)"


# ---- through the server --------------------------------------------------------------------------------------------------------

def test_dock_verbs_are_routed_by_the_page_that_sent_them(afos):
    """Design §5 S3: "dock.* is routed by the page that sent it" — a POST /api/dock naming browser "z8" reaches the Z8 browser's
    extension as the viewer's verb; one naming nothing (or "pc") is the PC's docked window as before; GET /api/dock carries the Z8
    browser's tabs beside the PC's windows, each browser's stops its own."""
    port, app, hands_dir = afos
    pc = FakeExtension(port, _pairing(hands_dir, "pc"))
    pc.pair()
    z8 = FakeExtension(port, _pairing(hands_dir, "z8"), origin=Z8_ORIGIN, browser="z8")
    z8.pair()
    seen = {"pc": [], "z8": []}

    def z8_side():
        m = z8.next()
        seen["z8"].append(m)
        z8.reply(m, ok=True, created=True, tab=70, window=7)
        z8.ws.send_text(json.dumps({"type": "event", "event": "dock.tabs", "current": 7, "windows": [{"id": 7, "tabs": [
            {"id": 70, "url": "https://web.whatsapp.com/", "title": "WhatsApp", "active": True}]}]}))
        m = z8.next()
        seen["z8"].append(m)
        z8.reply(m, ok=True)
        m = z8.next()
        seen["z8"].append(m)
        z8.reply(m, ok=True)

    def pc_side():
        m = pc.next()
        seen["pc"].append(m)
        pc.reply(m, ok=True, created=True, tab=4, window=3)
        pc.ws.send_text(json.dumps({"type": "event", "event": "dock.tabs", "window": 3, "tabs": [{"id": 4, "url": "https://orf.at/", "title": "ORF", "active": True}]}))
    tz, tp = threading.Thread(target=z8_side), threading.Thread(target=pc_side)
    tz.start()
    tp.start()
    assert _post(port, "/api/dock", {"op": "open", "text": "web.whatsapp.com", "browser": "z8"}) == (200, {"ok": True, "created": True, "tab": 70})
    assert _post(port, "/api/dock", {"op": "open", "text": "orf.at", **GEO}) == (200, {"ok": True, "created": True, "tab": 4, "window": 3})
    assert _wait(lambda: _get(port, "/api/dock")["z8"]["tabs"] and _get(port, "/api/dock")["tabs"])
    v = _get(port, "/api/dock")
    assert [(t["id"], t["url"]) for t in v["tabs"]] == [(4, "https://orf.at/")], "the PC's docked windows as before"
    assert [(t["id"], t["url"], t["active"]) for t in v["z8"]["tabs"]] == [(70, "https://web.whatsapp.com/", True)]
    assert v["z8"]["active"] == 70 and v["z8"]["paired"] is True and v["z8"]["stopped"] == [] and v["paired"] is True
    assert _post(port, "/api/dock", {"op": "show", "tab": 70, "browser": "z8"}) == (200, {"ok": True})
    assert _post(port, "/api/dock", {"op": "close", "tabs": [70], "browser": "z8"}) == (200, {"ok": True})
    tz.join()
    tp.join()
    assert [{k: x for k, x in m.items() if k != "id"} for m in seen["z8"]] == [
        {"cmd": "dock.show", "open": "https://web.whatsapp.com"}, {"cmd": "dock.show", "tab": 70}, {"cmd": "dock.close", "tabs": [70]}], seen["z8"]
    assert seen["pc"][0]["cmd"] == "dock.show" and seen["pc"][0]["open"] == "https://orf.at" and "slot" in seen["pc"][0], "the PC's verb carries the slot, the viewer's none"
    assert _post(port, "/api/dock", {"op": "open", "text": "orf.at", "browser": "mars"}) == (400, {"ok": False, "error": "unknown browser"})
    # the hands stopped in a Z8 tab: its button's red mark comes from the Z8's list, the PC's list stays empty
    z8.event(event="stopped", tab=70)
    assert _wait(lambda: _get(port, "/api/dock")["z8"]["stopped"] == [70])
    assert _get(port, "/api/dock")["stopped"] == []
    events = open(app._dp("events.jsonl"), encoding="utf-8").read()
    assert '"how": "z8"' in events and "web.whatsapp.com" in events, "a Z8 open is logged like a docked one (UN-110), marked as the Z8 browser's"


def test_the_viewers_verbs_need_the_z8_browser_and_a_chat_line_under_it_names_its_tab(afos):
    port, app, hands_dir = afos
    st, r = _post(port, "/api/dock", {"op": "open", "blank": True, "browser": "z8"})
    assert st == 200 and r["ok"] is False and "Z8 browser" in r["error"] and "not paired" in r["error"], r
    assert _get(port, "/api/dock")["z8"] == {"tabs": [], "active": None, "paired": False, "stopped": [], "mode": "viewer", "stream": False}
    from test_mailbox_server import outbox_texts
    app.cfg.brain = "fleet"
    # CFG-1705: the Coordinator is a busy session with a known id; its lines are mail in its outbox — what the session gets is read there
    app.fleet_client = type("F", (), {"read": lambda self: "", "_call": lambda self, *a, **kw: (0, "cfg-agent-fleet: busy, pid 11, context 40 %\n", ""),
                                      "at": lambda self, p: self})()
    app.session_record = lambda pid: {"status": "busy", "sessionId": "coord"}
    app.transcript_for = lambda pid: None
    lines = type("L", (), {"__getitem__": lambda self, i: outbox_texts(app.cfg.home, "coord")[i]})()
    app.viewer.event({"event": "dock.tabs", "windows": [{"id": 7, "tabs": [{"id": 70, "url": "https://web.whatsapp.com/", "title": "WhatsApp", "active": True}]}]})
    st, r = _post(port, "/api/chat", {"text": "read the newest message", "page": {"ztab": 70}})
    assert st == 200 and r.get("why") == "queued", r
    assert lines[-1] == ("read the newest message [AFOS: he is looking at https://web.whatsapp.com/ (the Z8 browser's tab 70 — the hands act there: "
                         "tools/hands.py --browser z8 read 70)]"), lines[-1]
    _post(port, "/api/chat", {"text": "hello", "page": {"ztab": 71}})
    assert lines[-1] == "hello"
