"""The Z8 browser's viewer, the server's half (CFG-1302 S3, design §2.2–2.4): the screenless browser on the Z8 (neko, our own
image, aos/browserproxy.py carries its stream) runs the afos-hands extension in VIEWER mode — paired with the broker as the
browser `z8` (aos/hands.py). There is one screen and its tabs: no window placement, no slot, no Windows helper. The extension
reports every tab of every window as dock.tabs (the mirror); the page draws one website button per tab with a Z8 chip, and
its verbs (POST /api/dock with browser "z8") become the extension's: a button → `dock.show {tab}` (the tab comes to the front,
the viewer shows), "+" → `dock.show {open: ""}` (his new-tab page, he types the address into the real address bar), × →
`dock.close {tabs}`; another chat tab pauses the viewer's video on the page and needs nothing here ("dock.hide does nothing").
The mirror is kept in memory only — a tab he closed is gone. A line typed under the viewer names the Z8 browser's tab by its
address (CFG-1441 style, never its title) so the Coordinator's hands act there (tools/hands.py --browser z8)."""
import threading
import urllib.parse

from . import hands, websites

TAB = "web:z8"   # the viewer's chat tab (static/dock.js Dock.VIEWER)
TABS_MAX, WINS_MAX = 200, 50
BAD_URL = "an http(s) address, please"
NEWTAB = ("chrome://newtab", "chrome://new-tab-page", "edge://newtab")


def _int(v):
    return isinstance(v, int) and not isinstance(v, bool)


def _tab(t, window):
    """One tab of the mirror: id, address (http(s) without #fragment, "" for his new-tab page or anything else), title,
    whether it is its window's active one, its window."""
    if not isinstance(t, dict) or not _int(t.get("id")):
        return None
    url = t.get("url") if isinstance(t.get("url"), str) else ""
    web = websites.valid_url(url)
    title = t.get("title") if isinstance(t.get("title"), str) and (web or url.startswith(NEWTAB)) else ""
    return {"id": t["id"], "url": urllib.parse.urldefrag(url)[0] if web else "", "title": title[:200], "active": t.get("active") is True, "window": window}


class Viewer:
    def __init__(self, broker):
        self.hands = broker
        self.lock = threading.Lock()
        self.tabs, self.active = [], None
        broker.on_viewer = self.event

    def view(self):
        """GET /api/dock's `z8`: the Z8 browser's tabs (flat), the one in front, whether its extension is paired, the tabs the
        hands are stopped in (their buttons' red marks)."""
        with self.lock:
            tabs, active = [dict(t) for t in self.tabs], self.active
        return {"tabs": tabs, "active": active, "paired": self.hands.connected(hands.Z8), "stopped": self.hands.stops(hands.Z8), "mode": "viewer"}

    def event(self, msg):
        """dock.tabs {windows: [{id, tabs}], current}: every tab of the Z8 browser now; the active tab of the window in front
        (current, else the first) is the one he looks at. Anything else: nothing."""
        if not isinstance(msg, dict) or msg.get("event") != "dock.tabs" or not isinstance(msg.get("windows"), list):
            return
        tabs, firsts = [], {}
        for w in msg["windows"][:WINS_MAX]:
            if not isinstance(w, dict) or not _int(w.get("id")) or not isinstance(w.get("tabs"), list):
                continue
            for t in (_tab(x, w["id"]) for x in w["tabs"][:TABS_MAX]):
                if t:
                    tabs.append(t)
                    if t["active"] and w["id"] not in firsts:
                        firsts[w["id"]] = t["id"]
        current = msg.get("current") if _int(msg.get("current")) else None
        active = firsts.get(current) if current in firsts else next(iter(firsts.values()), None)
        with self.lock:
            self.tabs, self.active = tabs[:TABS_MAX], active

    def op(self, body):
        """POST /api/dock {browser: "z8", op: open|show|close|hide} → (status, answer): the extension's verb in viewer mode
        (design §2.3). open: {url} ("" = his new-tab page); show: {tab}; close: {tabs}; hide: nothing to do (the page pauses)."""
        op = body.get("op") if isinstance(body, dict) else None
        if op == "hide":
            return 200, {"ok": True}
        if op == "open":
            url = body.get("url")
            if url != "" and not websites.valid_url(url):
                return 400, {"ok": False, "error": BAD_URL}
            r = self._relay({"cmd": "dock.show", "open": url})
            if r.get("ok") is not True:
                return 200, {"ok": False, "error": str(r.get("error") or "the Z8 browser did not open it")[:200]}
            return 200, {"ok": True, "created": r.get("created") is True, **({"tab": r["tab"]} if _int(r.get("tab")) else {})}
        if op == "show":
            tab = body.get("tab")
            if not _int(tab):
                return 400, {"ok": False, "error": "a tab id, please"}
            r = self._relay({"cmd": "dock.show", "tab": tab})
            return 200, {"ok": r.get("ok") is True, **({"error": str(r.get("error"))[:200]} if r.get("ok") is not True else {})}
        if op == "close":
            tabs = body.get("tabs")
            if not isinstance(tabs, list) or not 0 < len(tabs) <= TABS_MAX or not all(_int(t) for t in tabs):
                return 400, {"ok": False, "error": "the tabs to close, please"}
            r = self._relay({"cmd": "dock.close", "tabs": tabs})
            return 200, {"ok": r.get("ok") is True}
        return 400, {"ok": False, "error": "unknown action"}

    def _relay(self, cmd):
        if not self.hands.connected(hands.Z8):
            return {"ok": False, "error": hands.NO_Z8}
        r = self.hands.relay(cmd, hands.Z8)
        return r if isinstance(r, dict) else {"ok": False}

    def page_line(self, page):
        """The context a chat line typed under the viewer carries (CFG-1441 style, aos/dock.py page_line): the Z8 browser's tab he
        views, by its full address (brackets percent-encoded, never its title) and its id for the hands — tools/hands.py
        --browser z8. None for anything that is not one of its tabs."""
        tab = page.get("ztab") if isinstance(page, dict) else None
        if not _int(tab):
            return None
        with self.lock:
            t = next((x for x in self.tabs if x["id"] == tab), None)
        if t is None:
            return None
        hands_note = f"(the Z8 browser's tab {tab} — the hands act there: tools/hands.py --browser z8 read {tab})"
        if not t["url"]:
            return f"[AFOS: he is looking at his new-tab page in the Z8 browser {hands_note}]"
        url = urllib.parse.quote(t["url"], safe=":/?#&=%+@,;!$'()*~.-_")
        return f"[AFOS: he is looking at {url} {hands_note}]"
