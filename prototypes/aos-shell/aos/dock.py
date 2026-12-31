"""The docked browser (CFG-1328, the DEV Q-1328-9 and the fix round of 2026-12-07): a normal Chrome window — tab strip, address
bar, bookmarks bar, as he has them — placed exactly over the chat's content area, following when AFOS moves or resizes,
hidden when the chat shows something else, and owned by the AFOS window (Windows) so it stays above AFOS but never above
other apps. The DEV, verbatim: "can we at least control windows so they fall in place with where an iframe would be?"; "the
browser should keep its adress bar and the favorites bar, as well as the open tabs bar if any"; "the plus website should just
open a blank chrome page"; "the websites i already closed should not stay in the tabs". Since CFG-1401 part 2 (the DEV
Q-1401-WINDOWS "One window per AFOS tab", replacing his earlier "use one chrome window with tabs for all websites"; his words:
"the plus website in the top row of the coordinator menu should open a new tab, not merge websites into the same chrome
pseudo tab. the favorites also. chrome has its own control for sub-tabs") every website AFOS opens is a docked window of its
own — one AFOS tab each, its tab strip the pages that site opened; AFOS shows one at a time (current) and the others are
hidden. CFG-1409 (the DEV: "maximizing (p3) should pseudo maximize the chrome tab ... within afos, so that only top and bottom bar
remain visible. restoring the window sends it back within the chat widget"): the page also sends AFOS's area between its bars;
the extension places a maximized window there and the next maximize back.

The page (static/dock-ui.js) sends CSS pixels only — the slot's rect, its innerWidth/innerHeight, where its window starts —
to POST /api/dock; this module relays open / show / hide / close / go to the afos-hands extension (aos/hands.py relay:
dock.* only), which places the window from Chrome's own zoom and window bounds (extension/afos-hands/geom.js) and answers
with the numbers: one "dock-geom" line per placement in state/hands/log.jsonl, numbers only. The extension reports the docked
windows' tabs (dock.tabs) on every change; the chat's website buttons are that mirror, kept in memory only — a tab or window
he closed is simply gone. On Windows (the live shell) every NEW window first opens on the extension's marker page — its title
carries a one-time marker — and tools/dock-owner.ps1 makes AFOS its owner (SetWindowLongPtr GWLP_HWNDPARENT) and measures
its invisible frame; then the site loads. Elsewhere the site loads at once.

CFG-1389 (the DEV: "the bottom left of afos shows a strange gray box when chrome windows are in background that disappears when
chrome windows are in forground"): a minimized window AFOS owns has no taskbar button, and Windows draws such a window as a
caption stub at the bottom left. So on Windows the docked window is never minimized: the persistent Windows helper (the one the
LibreOffice dock runs, tools/office-dock.ps1) hides it (SW_HIDE — a hidden window draws nothing) and shows it again without
activating it (SW_SHOWNOACTIVATE) once the extension has placed it; the extension only learns it is hidden. A website that
gives way to another one is hidden the same way first. The handle of each window is the owner step's, or — a restarted server
— the one browser window AFOS owns (one docked window), or the one its marker page names (several). Without one: minimized.
CFG-1399 (the DEV: "tabbed chrome windows should not be moveable by the user, nor maximizable or minimizable"): the owner step
locks what Windows lets it ("dock-owner" line: what took; since CFG-1409 maximize stays, AFOS answers it); the extension puts
the window back after any other change ("dock-snap" line, numbers only). CFG-1388: a window the extension found again after
a browser restart (relinked) is owned again through its marker page, and hidden when AFOS does not show it.

CFG-1440 (the user: "trying to open a new website in THIS (coordinator) tab, opens it in the stranded web browser widget instead
... the browsers in the web widget get no tab buttons"): every docked window lives in the chat's tab row, or in the browser's
pane — opened from the pane ({pane: true}), or its button dragged there (op "home"). The mirror flags the pane's windows
(`pane: true`), and the page draws each where it lives. Kept in state/dock-panes.json (window ids only) so an AFOS restart
keeps it; a window the mirror listed and then lost is gone from it; the pane removed: every window is the chat's again.

CFG-1449 (the user: "having two or more websites open side by side is something every user will expect to work"; "web pages
should NOT move between layout elements except if dragged by the user"; "we need to keep track of which website was opened in
which widget, taking into account the possibility of multiple browser widgets and multiple chat widgets and on a fresh start
we need to reconstruct what was open where it was open"; Q-1449-REMOVE "Close them"): every docked window has a HOME — its
desktop and its place there, the chat widget ("chat") or one of that desktop's browser widgets (a pane id) — and each place
shows its own website at the same time as every other: a show or an open steps aside only the window shown in the same place
(`shown`, one per place); the extension (0.13) is told `keep` and steps nothing aside itself. A window moves only by his drag
(op "home"); a browser widget removed closes its websites (close_place), dragged onto the chat it hands them to the chat
(move_place); a desktop deleted closes its own (close_desk). Kept in state/dock-homes.json with each window's addresses and
title (CFG-1440's dock-panes.json is taken up once). A window that leaves the mirror is kept a moment (`gone`): one the link
stayed up for GONE_HOLD after was closed by him and is forgotten; one the extension finds again after a browser restart under a
new id (its `was`, or — an older extension — its tabs' addresses) keeps its home; one the extension still waits for (`pending`)
sleeps where it was, and once the extension gave up it is ready to be reopened there (op open {restore}: its tabs, its place,
its place's front again) — its button stays in its place until then, or until his × forgets it."""
import json
import math
import os
import re
import secrets
import subprocess
import threading
import time
import urllib.parse

from . import websites, winshare
from .version import TITLE

RETIRED = "dock.json"   # the first build's per-site record: its closed sites must never come back (the DEV)
PANES = "dock-panes.json"   # CFG-1440: the docked windows that lived in the browser's pane (their ids) — taken up once, then gone
HOMES = "dock-homes.json"   # CFG-1449: every docked window's home, and the websites that left the mirror (gone / sleeping)
CHAT = "chat"   # the chat widget's place; a browser widget's place is its pane id
PLACE_RX = re.compile(r"^(chat|pane-\d{1,4}|chatw-\d{1,4})$")   # the chat, a browser widget, a chat widget (CFG-1455)
DEFAULT_DESK = "default"
GONE_HOLD = 15        # s a window that left the mirror is kept while the link stays up — longer, and he closed it
RELINK_HOLD = 130     # s an older extension (no `pending`) may still find a lost window again after a new pairing (its RELINK_MS)
FRESH_S = 30          # s a window just opened may go unlisted; one the extension never reports by then has no home
URLS_MAX, GONE_MAX = 20, 60
TAB = "web:dock"   # the docked browser's chat tab (static/dock.js Dock.TAB) — as a pane on the desk, the browser's pane
MARK = "AFOS dock "
OWNER_DEFAULT = TITLE
TITLE_RX = re.compile(r"^[A-Za-z0-9 ._:()·-]{1,60}$")   # what may reach PowerShell's command line as the owner's title
HWND_RX = re.compile(r"^0x[0-9a-f]{1,16}$")   # a window handle as the owner step printed it
NEWTAB = ("chrome://newtab", "chrome://new-tab-page", "edge://newtab")   # his new-tab page, in Chrome or in Edge (CFG-1444)
NO_EXTENSION = "docked websites need the AFOS hands extension, paired with this AFOS — ↗ opens the site in a Chrome tab"
BAD_URL, BAD_GEO = "an http(s) address, please", "the slot in CSS pixels, please"
HELPER_TIMEOUT, TABS_MAX, WINS_MAX = 30, 200, 100
RECT = ("left", "top", "width", "height")
# what the owner step takes off a docked window (CFG-1399); CFG-1409: maximize no longer — AFOS's pseudo-maximize answers it
LOCKS = ("minbox", "move")
STATES = ("normal", "minimized", "maximized", "fullscreen")


def _num(v, lo, hi):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v) and lo <= v <= hi


def _pick(d, limits):
    if not isinstance(d, dict) or set(d) != set(limits):
        return None
    if not all(_num(d[k], *limits[k]) for k in limits):
        return None
    return {k: round(d[k], 2) if isinstance(d[k], float) else d[k] for k in limits}


SLOT_LIMITS = {"left": (-2000, 40000), "top": (-2000, 40000), "width": (20, 40000), "height": (20, 40000)}
INNER_LIMITS = {"width": (50, 40000), "height": (50, 40000)}
AT_LIMITS = {"x": (-40000, 40000), "y": (-40000, 40000)}


def valid_geo(body):
    """{slot, inner, at[, area]} as the page measured them (CSS px; the window's screen spot; CFG-1409: AFOS's area between its
    top and bottom bar, where a pseudo-maximized window goes — optional, an older page sends none), or None."""
    if not isinstance(body, dict):
        return None
    g = {"slot": _pick(body.get("slot"), SLOT_LIMITS), "inner": _pick(body.get("inner"), INNER_LIMITS),
         "at": _pick(body.get("at"), AT_LIMITS)}
    if not all(g.values()):
        return None
    if "area" in body:
        area = _pick(body["area"], SLOT_LIMITS)
        if area is None:
            return None
        g["area"] = area
    return g


def _rect(r):
    return {k: r[k] for k in RECT} if isinstance(r, dict) and all(_num(r.get(k), -1e6, 1e6) for k in RECT) else None


def _wid(v):
    """A Chrome window or tab id as the extension sends it."""
    return isinstance(v, int) and not isinstance(v, bool)


def geom_line(g):
    """What the extension measured for one placement, numbers only (no address, no title): the hands log's "dock-geom"."""
    if not isinstance(g, dict):
        return None
    out = {"kind": "dock-geom"}
    for k in ("slot", "afos", "target", "actual"):
        if _rect(g.get(k)):
            out[k] = _rect(g[k])
    inner = g.get("inner")
    if isinstance(inner, dict) and all(_num(inner.get(k), 0, 1e6) for k in ("width", "height")):
        out["inner"] = {"width": inner["width"], "height": inner["height"]}
    if _num(g.get("zoom"), 0, 100):
        out["zoom"] = g["zoom"]
    if isinstance(g.get("insets"), list) and len(g["insets"]) == 4 and all(_num(v, -1e3, 1e3) for v in g["insets"]):
        out["insets"] = list(g["insets"])
    return out


def visible_insets(window, frame, content, scale):
    """The docked window's invisible frame [l, t, r, b] in DIPs, measured at steady state (live test 3: [7,0,7,7] from the
    window's birth left it 6/2/6/5 px inside the slot): DWM's visible frame against the window rect — unless the window's own
    page child sits farther from the right/bottom edge than that (+ its 1 px visible border), then those, the left mirroring
    the right (a vertical tab strip hides the left gap). Physical px in, DIPs out; None for anything that makes no sense."""
    w, f, c = _rect(window), _rect(frame), _rect(content)
    if not w or not f or not _num(scale, 0.5, 5):
        return None
    ins = [f["left"] - w["left"], f["top"] - w["top"], w["left"] + w["width"] - f["left"] - f["width"],
           w["top"] + w["height"] - f["top"] - f["height"]]
    if c:
        cr = w["left"] + w["width"] - c["left"] - c["width"] - 1
        cb = w["top"] + w["height"] - c["top"] - c["height"] - 1
        if cr > ins[2] + 2 or cb > ins[3] + 2:
            ins = [max(cr, ins[2]), ins[1], max(cr, ins[2]), max(cb, ins[3])]
    ins = [round(v / scale) for v in ins]
    return ins if all(0 <= v <= 40 for v in ins) else None


def _desk_ok(d):
    return isinstance(d, str) and 0 < len(d) <= 40 and d == d.strip()


def _home(rec):
    """A home as kept in dock-homes.json, cleaned — {desk, place, front, urls, active, title} — or None (CFG-1449)."""
    if not isinstance(rec, dict) or not _desk_ok(rec.get("desk")) or not isinstance(rec.get("place"), str) or not PLACE_RX.match(rec["place"]):
        return None
    urls = [u for u in rec.get("urls", []) if isinstance(u, str) and (u == "" or websites.valid_url(u))][:URLS_MAX] \
        if isinstance(rec.get("urls"), list) else []
    act = rec.get("active") if isinstance(rec.get("active"), int) and not isinstance(rec.get("active"), bool) else 0
    title = rec.get("title") if isinstance(rec.get("title"), str) else ""
    return {"desk": rec["desk"], "place": rec["place"], "front": rec.get("front") is True, "urls": urls,
            "active": act if 0 <= act < len(urls) else 0, "title": title[:200]}


def _gone(g):
    if not isinstance(g, dict) or not isinstance(g.get("key"), str) or not re.match(r"^z\d{1,9}$", g["key"]) or not _wid(g.get("was")) \
            or g.get("state") not in ("gone", "waiting", "asleep") or not _num(g.get("at"), 0, 1e12):
        return None
    home = _home(g.get("home"))
    if home is None:
        return None
    hold = g.get("hold") if _num(g.get("hold"), 0, 1e6) else GONE_HOLD
    since = g.get("since") if _num(g.get("since"), 0, 1e12) else None
    return {"key": g["key"], "was": g["was"], "state": g["state"], "at": g["at"], "since": since, "hold": hold, "home": home,
            **({"bg": True} if g.get("bg") is True else {})}


def _shape(w):
    """(urls, active index, the active tab's title) of a mirrored window — what its home keeps to find it again and reopen it."""
    urls = [t["url"] for t in w["tabs"]][:URLS_MAX]
    act = next((i for i, t in enumerate(w["tabs"][:URLS_MAX]) if t["active"]), 0)
    title = w["tabs"][act]["title"] if w["tabs"] else ""
    return urls, act, title


def _tab(t):
    """One tab of the mirror: its id, its address (http(s) without #fragment; "" for his new-tab page or anything else), its
    title (none for a page that is neither: the marker page's title is the server's), whether it is the window's active one."""
    if not isinstance(t, dict) or not isinstance(t.get("id"), int) or isinstance(t.get("id"), bool):
        return None
    url = t.get("url") if isinstance(t.get("url"), str) else ""
    web = websites.valid_url(url)
    title = t.get("title") if isinstance(t.get("title"), str) and (web or url.startswith(NEWTAB)) else ""
    return {"id": t["id"], "url": urllib.parse.urldefrag(url)[0] if web else "", "title": title[:200], "active": t.get("active") is True}


def _run(argv, cwd, timeout):
    r = subprocess.run(argv, cwd=cwd, capture_output=True, timeout=timeout)
    return r.returncode, r.stdout.decode("utf-8", "replace"), r.stderr.decode("utf-8", "replace")


def _winpath(path):
    return subprocess.run(["wslpath", "-w", path], capture_output=True, text=True, timeout=10).stdout.strip()


class _Helper:
    """A tools/*.ps1 through powershell.exe, from a /mnt/c cwd (never \\\\wsl.localhost) → its one JSON line."""

    def __init__(self, script, runner=_run, winpath=_winpath):
        self.script, self.runner, self.winpath = script, runner, winpath

    def _call(self, args):
        try:
            path = winshare.prefer(self.winpath(self.script))
            argv = ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", path, *args]
            rc, out, err = self.runner(argv, cwd="/mnt/c", timeout=HELPER_TIMEOUT)
            other = winshare.alt(path)
            if other and winshare.missing(f"{out}\n{err}"):   # PowerShell exits 0 when the -File script is not there
                # 2026-12-19: Windows could not see \\wsl.localhost (\\wsl$ worked) — retry there, and keep using it
                rc, out, err = self.runner([*argv[:6], other, *args], cwd="/mnt/c", timeout=HELPER_TIMEOUT)
                if not winshare.missing(f"{out}\n{err}"):
                    winshare.use_dollar(f"{os.path.basename(self.script)}: {winshare.LOCALHOST} said 'does not exist'")
        except (OSError, subprocess.SubprocessError) as e:
            return {"ok": False, "error": f"the helper did not run: {type(e).__name__}"}
        line = next((x for x in reversed((out or "").replace("\r", "").split("\n")) if x.strip().startswith("{")), "")
        try:
            r = json.loads(line)
        except ValueError:
            r = None
        if rc != 0 or not isinstance(r, dict):
            return {"ok": False, "error": f"the helper failed (exit {rc}): {(err or out or '').strip()[:200]}"}
        if r.get("ok") is not True:
            return {"ok": False, "error": str(r.get("error") or "the helper found no window")[:200]}
        return r


class Owner(_Helper):
    """tools/dock-owner.ps1: the AFOS window becomes the docked window's owner; the docked window's invisible frame."""

    def adopt(self, marker, owner_title):
        return self._call(["-Popup", marker, "-Owner", owner_title])


class Measurer(_Helper):
    """tools/afos-content.ps1 (the DEV's live test 2: inferring the frame was ~100 px off): where the AFOS page itself starts
    inside the AFOS window — its Chrome_RenderWidgetHostHWND child against the window, physical pixels / the monitor's
    scale → {dx, dy} DIPs, the window's size in DIPs (to see later that it changed), the page's rect in DIPs."""

    def measure(self, owner_title, hint, dock=None):
        """…and with dock (the docked window's handle, as the owner step returned it): that window's visible frame now."""
        args = ["-Owner", owner_title]
        if isinstance(hint, dict) and all(_num(hint.get(k), 1, 1e5) for k in ("width", "height")):
            args += ["-Width", str(round(hint["width"])), "-Height", str(round(hint["height"]))]
        if isinstance(dock, str) and HWND_RX.match(dock):
            args += ["-Dock", dock]
        r = self._call(args)
        if r.get("ok") is not True:
            return r
        w, c, s = _rect(r.get("window")), _rect(r.get("content")), r.get("scale")
        if not w or not c or not _num(s, 0.5, 5):
            return {"ok": False, "error": "the measurement made no sense"}
        dip = lambda v: round(v / s, 2)   # noqa: E731
        out = {"ok": True, "dx": dip(c["left"] - w["left"]), "dy": dip(c["top"] - w["top"]), "width": dip(w["width"]),
               "height": dip(w["height"]), "rect": {k: dip(c[k]) for k in RECT}, "scale": s}
        d = r.get("dock") if isinstance(r.get("dock"), dict) else {}
        ins = visible_insets(d.get("window"), d.get("frame"), d.get("content"), d.get("scale", s))
        return {**out, "insets": ins} if ins else out


class Dock:
    def __init__(self, state_dir, hands, owner=None, measurer=None, spawn=None, windows=None, places=None, clock=time.time):
        self.hands, self.owner, self.measurer = hands, owner, measurer
        self.windows = windows   # the persistent Windows helper (aos/office.Driver): hide / show a docked window (CFG-1389)
        self.spawn = spawn or (lambda f: threading.Thread(target=f, daemon=True).start())
        # CFG-1449: the App's layout — {"desk": the active desktop, "panes": its browser widgets' pane ids}
        self.places = places or (lambda: {"desk": DEFAULT_DESK, "panes": []})
        self.clock = clock
        self.lock, self.relay_lock = threading.Lock(), threading.Lock()
        # the extension's mirror — one entry per docked window (CFG-1401 part 2: one per AFOS website tab), every docked tab
        # flat — the one AFOS shows (current: the extension's), and the docked windows' invisible frame (all alike)
        self.wins, self.tabs, self.current, self.insets = [], [], None, None
        self.content, self.zoom = None, 1   # where the AFOS page starts in its window (measured), for which inner size
        # the last placement asked for, and how long a new window is given to settle before its frame is measured (at its
        # birth DWM still reported a thinner one: live test 3)
        self.last, self.settle_s = None, 1.5
        # per docked window: its handle (the owner step finds it); whether Windows has it hidden now (None: not known — a
        # restarted server shows it rather than leave it hidden); the windows a lookup already ran for
        self.hwnds, self.hidden, self.looked = {}, {}, set()
        self.adopting = set()   # new windows whose owner step still runs: their handle comes with it, never looked up meanwhile
        # CFG-1449: every docked window's home ({desk, place, front, urls, active, title}); the windows that left the mirror
        # (gone, waiting for the extension, asleep — ready to be reopened); the windows AFOS shows now (one per place); the
        # windows just opened that the mirror has not listed yet (window → when); where each window was placed last (its settle)
        self.state_dir = state_dir
        # CFG-1597: the docked windows' frame is the same for all of them on this PC — the one measured last is kept with the
        # homes, so a restarted server that finds no handle (yet) still places them by it; frame_live: measured since this start
        self.homes, self.gone, self.seq, self.insets = self._load_homes()
        self.frame_live = False
        self.shown, self.fresh, self.geo = set(), {}, {}
        # CFG-1808: the windows taken back (found again after a browser restart, or opened from a docked browser) that the page
        # has not shown or hidden in their widget yet — window → a number that grows (the newest taken last)
        self.taken, self.take_seq = {}, 0
        self.shown_known = False   # what is on the screen: unknown after an AFOS start until it shows something or the first mirror
        # the windows the mirror listed last (one listed and then lost has gone — one just opened and not listed yet keeps its
        # home; the kept ones count as listed: the first mirror after an AFOS restart tells which are still there)
        self.listed = set(self.homes)
        self._take_panes()
        hands.on_dock = self.event
        try:
            os.remove(os.path.join(state_dir, RETIRED))   # the per-site record of the first build (sites he closed)
        except OSError:
            pass

    def view(self):
        with self.lock:
            changed = self._age(None, mirror=False)
            wins = [{"id": w["id"], "tabs": [dict(t) for t in w["tabs"]], "max": w["max"], **self._where(w["id"]),
                     **({"taken": self.taken[w["id"]]} if w["id"] in self.taken else {})} for w in self.wins]
            tabs, current, shown = [dict(t) for t in self.tabs], self.current, sorted(self.shown)
            asleep = [self._sleeper(g) for g in self.gone if g["state"] in ("waiting", "asleep")]
        if changed:
            self._save_homes()
        return {"tabs": tabs, "windows": wins, "current": current, "window": bool(wins), "paired": self.hands.connected(),
                "insets": self.insets, "shown": shown, "asleep": asleep}

    def _where(self, win):
        rec = self.homes.get(win)
        return {"home": {"desk": rec["desk"], "place": rec["place"]}, "front": rec["front"]} if rec else {}

    @staticmethod
    def _sleeper(g):
        """A website that left the mirror and sleeps in its place: its button there (ready: it can be reopened now)."""
        h = g["home"]
        url = h["urls"][h["active"]] if h["urls"] else ""
        return {"key": g["key"], "desk": h["desk"], "place": h["place"], "front": h["front"], "title": h["title"], "url": url,
                "ready": g["state"] == "asleep", "bg": g.get("bg") is True}

    def park(self, url, place=CHAT, title=""):
        """CFG-1753 (the user 2026-12-24: "open your tabs withoput focusing them, not disturbing youtube. as a matter of fact: always
        do it in the background except if told explicitly sth like open xy for me"; Q-1753-BG replaced Q-1689-TAB "New tab, shown"
        for the opens he did not ask for): a website a session opened on its own waits in `place` on the active desktop as a
        background button — a sleeping website (bg), ready, never its place's front, so no page reopens it by itself; the browser
        is asked nothing (no window, no focus; what is shown there, a YouTube video, plays on). His click reopens it there (open
        {restore}). The same address parked in that place already: that button. → {ok, key} | {ok: False, error}."""
        if not isinstance(url, str) or not websites.valid_url(url):
            return {"ok": False, "error": BAD_URL}
        if not isinstance(place, str):
            return {"ok": False, "error": "a place on this desktop, please"}
        p = self.places()
        desk = p.get("desk") if _desk_ok(p.get("desk")) else DEFAULT_DESK
        if place != CHAT and place not in (p.get("panes") or []):
            place = CHAT   # a widget that is not on the desk (any more): the chat, as open does
        title = title[:200] if isinstance(title, str) else ""
        with self.lock:
            same = next((g for g in self.gone if g.get("bg") and g["state"] == "asleep" and g["home"]["urls"] == [url]
                         and g["home"]["desk"] == desk and g["home"]["place"] == place), None)
            if same is None:
                self.seq += 1
                # was: no Chrome window ever had it — a negative id, which no window the extension finds again can match
                same = {"key": f"z{self.seq}", "was": -self.seq, "state": "asleep", "at": self.clock(), "since": None, "hold": GONE_HOLD,
                        "home": {"desk": desk, "place": place, "front": False, "urls": [url], "active": 0, "title": title}, "bg": True}
                self.gone.append(same)
                self.gone = self.gone[-GONE_MAX:]
            key = same["key"]
        self._save_homes()
        return {"ok": True, "key": key}

    # ---- the page's verbs ---------------------------------------------------------------------------------------------
    def front_of(self, place=CHAT):
        """CFG-1469: the docked window the active desktop shows in `place` (its front one, else the first there) — else any docked
        window of the desktop, with its place — as (window id, place); None without one. A taskbar click on Chrome brings it forward
        instead of opening another."""
        p = self.places()
        desk = p.get("desk") if _desk_ok(p.get("desk")) else DEFAULT_DESK
        with self.lock:
            here = [(w["id"], self.homes[w["id"]]) for w in self.wins if w["id"] in self.homes and self.homes[w["id"]]["desk"] == desk]
        mine = [(w, h["place"]) for w, h in here if h["place"] == place]
        front = [x for x in mine if self.homes.get(x[0], {}).get("front")]
        return (front or mine or [(w, h["place"]) for w, h in here] or [None])[0]

    def open(self, url, geo, owner_title=None, place=CHAT, restore=None, tabs=None):
        """A website (url; "" = his new-tab page) in a docked window of its own (CFG-1401 part 2, the DEV Q-1401-WINDOWS "One window
        per AFOS tab"), created over the slot — on Windows on its marker page first, adopted by the helper, then the site. CFG-1449:
        it lives in `place` on the active desktop (the chat, or a browser widget there); only the website shown in that same place
        steps aside first (hidden by Windows, CFG-1389). restore: a sleeping website's key — it comes back where it was, with
        its tabs, its place's front again. tabs (CFG-1469): more web addresses opened as that window's further tabs — Chrome's own
        startup pages when the taskbar's Chrome is clicked."""
        if restore is None and url != "" and not websites.valid_url(url):
            return {"ok": False, "error": BAD_URL}
        g = valid_geo(geo)
        if g is None:
            return {"ok": False, "error": BAD_GEO}
        p, extra, sleeper = self.places(), [], None
        desk = p.get("desk") if _desk_ok(p.get("desk")) else DEFAULT_DESK
        if restore is None and isinstance(tabs, list):
            extra = [u for u in tabs if isinstance(u, str) and websites.valid_url(u)][:20]
        if restore is not None:
            with self.lock:
                sleeper = next((x for x in self.gone if x["key"] == restore), None)
            if sleeper is None or sleeper["state"] != "asleep":
                return {"ok": False, "error": "that website is not ready to come back yet"}
            h = sleeper["home"]
            desk, place = h["desk"], h["place"]
            url = h["urls"][h["active"]] if h["urls"] else ""
            extra = [u for i, u in enumerate(h["urls"]) if i != h["active"] and u]
        elif place != CHAT and place not in (p.get("panes") or []):
            place = CHAT   # a browser widget that is not on the desk (any more): the chat
        if not self.hands.connected():
            return {"ok": False, "error": NO_EXTENSION}
        marker = MARK + secrets.token_hex(6) if self.owner else None
        title = owner_title if isinstance(owner_title, str) and TITLE_RX.match(owner_title) else OWNER_DEFAULT
        self._hide_place(desk, place)
        r = self._placed({"cmd": "dock.show", "open": url, **g, "keep": True, **({"marker": marker} if marker else {}),
                          **({"minimize": False} if self.windows else {}), **({"tabs": extra} if extra else {})}, g, title)
        if r.get("ok") is not True:
            return {"ok": False, "error": str(r.get("error") or "the browser did not open it")[:200]}
        window = r.get("window") if _wid(r.get("window")) else None
        if window is not None:
            self.current, self.shown_known = window, True
            self.shown.add(window)
            self.geo[window] = g
            with self.lock:
                if sleeper is not None:
                    self.gone = [x for x in self.gone if x is not sleeper]
                    home = dict(sleeper["home"])
                else:
                    home = {"desk": desk, "place": place, "front": True, "urls": [url] if url else [], "active": 0, "title": ""}
                self.homes[window] = home
                self.fresh[window] = self.clock()
                self._front(window)
            self._save_homes()
        if r.get("created") is True and marker:
            self.adopting.add(window)
            self.spawn(lambda: self._adopt(marker, title, r.get("tab"), url, window))
        elif r.get("created") is not True:
            self._win_show(self.current)   # an extension before 0.10: a new tab in its one window, which Windows had hidden
        # CFG-1401: the new Chrome tab's id (on Windows the marker page's tab, where the site then loads) and its window — the
        # page makes the window a chat tab of its own; the tabs a site opens itself stay its sub-tabs in Chrome's strip
        out = {"ok": True, "created": r.get("created") is True}
        if _wid(r.get("tab")):
            out["tab"] = r["tab"]
        if window is not None:
            out["window"] = window
        return out

    def go(self, win, tab, url):
        """CFG-1563: a session's open lands in the browser pane already showing its origin — that window's tab loads the address
        (Chrome navigates and so reloads it; no new window). True when the extension did it."""
        if not _wid(win) or not _wid(tab) or not websites.valid_url(url) or not self.hands.connected():
            return False
        with self.lock:
            mine = any(w["id"] == win and any(t["id"] == tab for t in w["tabs"]) for w in self.wins)
        if not mine:
            return False
        with self.relay_lock:
            r = self.hands.relay({"cmd": "dock.go", "tab": tab, "url": url})
        return isinstance(r, dict) and r.get("ok") is True

    def op(self, body):
        """POST /api/dock {op: show|hide|close|home|forget} → (status, answer); open is App.dock_op's (the address)."""
        op = body.get("op") if isinstance(body, dict) else None
        if op == "home":   # CFG-1449: his drag — a docked window moves to another place on the active desktop
            win, place = body.get("win"), body.get("place")
            p = self.places()
            with self.lock:
                known = _wid(win) and win in self.homes
            if not known or not isinstance(place, str) or (place != CHAT and place not in (p.get("panes") or [])):
                return 400, {"ok": False, "error": "a docked window and the place on this desktop it goes to, please"}
            self.move(win, p.get("desk") if _desk_ok(p.get("desk")) else DEFAULT_DESK, place)
            return 200, {"ok": True}
        if op == "park":   # CFG-1753: a session's open he did not ask for — a background button in its place, nothing shown
            if not isinstance(body.get("text"), str) or not isinstance(body.get("place", CHAT), str):
                return 400, {"ok": False, "error": "an address and a place, please"}
            r = self.park(body["text"], body.get("place", CHAT), body.get("title") or "")
            return (200 if r["ok"] else 400), r
        if op == "forget":   # his × on a sleeping website's button: it is not coming back
            with self.lock:
                n = len(self.gone)
                self.gone = [g for g in self.gone if not (g["key"] == body.get("key") and g["state"] in ("waiting", "asleep"))]
                done = len(self.gone) != n
            if done:
                self._save_homes()
            return (200, {"ok": True}) if done else (400, {"ok": False, "error": "no such sleeping website"})
        if op == "show":
            g, tab, win = valid_geo(body), body.get("tab"), body.get("win")
            if g is None or ("tab" in body and not _wid(tab)) or ("win" in body and not _wid(win)):
                return 400, {"ok": False, "error": BAD_GEO}
            owner = body.get("owner")
            return 200, self._show(g, tab, owner if isinstance(owner, str) and TITLE_RX.match(owner) else OWNER_DEFAULT, win=win)
        if op == "hide":   # CFG-1449: that window (its slot covered, its place gone from the screen); none named: every one shown
            win = body.get("win")
            if "win" in body and not _wid(win):
                return 400, {"ok": False, "error": "a docked window, please"}
            if "why" in body and body.get("why") != "hidden":
                return 400, {"ok": False, "error": "why: hidden, or no reason"}
            # CFG-1409 reopened: the page hidden (why: hidden) may only be covered — on Windows his maximize of the docked window
            # itself covers AFOS. The extension knows whether AFOS is gone (its tab not in front, its window minimized); covered,
            # nothing is hidden. An extension that cannot say (before 0.14): hidden as before
            if body.get("why") == "hidden" and self.hands.connected():
                r = self._relay({"cmd": "dock.away"})
                if r.get("ok") is True and r.get("away") is False:
                    return 200, {"ok": True, "kept": True}
            for w in ([win] if "win" in body else sorted(self.shown) or ([self.current] if self.current is not None else [])):
                self._hide(w)
            return 200, {"ok": True}
        tabs = body.get("tabs") if op == "close" else None
        if not isinstance(tabs, list) or not 0 < len(tabs) <= TABS_MAX or not all(isinstance(t, int) and not isinstance(t, bool) for t in tabs):
            return 400, {"ok": False, "error": "unknown action"}
        if not self.hands.connected():
            return 200, {"ok": True}
        self.hands.log({"kind": "dock-close", "route": "button", "tabs": len(tabs)})   # CFG-1630: who closed it, on record
        r = self._relay({"cmd": "dock.close", "tabs": tabs})
        return 200, {"ok": r.get("ok") is True}

    def _show(self, g, tab, title=OWNER_DEFAULT, win=None):
        """The website AFOS shows in its place (win: his click on its button — the window shown in the SAME place steps aside
        first, never another place's: CFG-1449), placed by the extension, then shown by Windows."""
        if not self.hands.connected():
            return {"ok": False, "error": NO_EXTENSION}
        target = win if win is not None else self.current
        if target is not None:
            self._hide_place(*self._place_of(target), but=target)
        r = self._placed({"cmd": "dock.show", **g, **({"win": win} if win is not None else {}), **({"tab": tab} if tab is not None else {}),
                          "keep": True, **({"minimize": False} if self.windows else {})}, g, title)
        if r.get("gone") is True:   # he closed that window while nothing listened: its button goes, never a new window
            with self.lock:
                self._set_mirror([w for w in self.wins if w["id"] != target], None)
                self.homes.pop(target, None)
                self.shown.discard(target)
            self._save_homes()
            return {"ok": False, "gone": True, "error": "the docked window is closed"}
        if r.get("ok") is not True:
            return {"ok": False, "error": str(r.get("error") or "the browser did not show it")[:200]}
        if _wid(r.get("window")):
            self.current = r["window"]
        elif win is not None:
            self.current = win
        if self.current is not None:
            self.shown.add(self.current)
            self.shown_known = True
            self.geo[self.current] = g
            with self.lock:
                changed = self._front(self.current)
            if changed:
                self._save_homes()
        self._win_show(self.current)   # placed while still hidden; now Windows shows it (CFG-1389)
        self._frame_late(self.current)
        return {"ok": True}

    def _frame_late(self, win):
        """CFG-1597: a restarted server learns a docked window's handle only when Windows shows it — after the page was measured
        without its frame. With no frame measured since this start (the kept one may be another DPI's), the page is measured again with that handle (once per handle) and the window
        placed by the frame, never left a few pixels off until the page's size changes."""
        h = self.hwnds.get(win) if win is not None else None
        if self.measurer and not self.frame_live and h and self.content is not None and self.content.get("dock") != h:
            self.spawn(lambda: self._settle(win, wait=False))

    def _hide(self, win):
        """That docked window off the screen: hidden by Windows (the extension told minimize: false — no caption stub, CFG-1389),
        else minimized by the extension."""
        if win is None:
            return
        self.taken.pop(win, None)   # CFG-1808: a window taken back that the page hid in its widget — the page has decided
        by_windows = self._win("dockhide", win)   # still counted as shown meanwhile: a handle looked up now is not hidden twice
        self.shown.discard(win)
        if by_windows:
            if self.hands.connected():
                self._relay({"cmd": "dock.hide", "win": win, "minimize": False})
        elif self.hands.connected():
            self._relay({"cmd": "dock.hide", "win": win})

    def _place_of(self, win):
        with self.lock:
            rec = self.homes.get(win)
            if rec:
                return rec["desk"], rec["place"]
        p = self.places()
        return (p.get("desk") if _desk_ok(p.get("desk")) else DEFAULT_DESK), CHAT

    def _hide_place(self, desk, place, but=None):
        """CFG-1449: the window shown in that place steps aside — only that place's; every other place keeps its website."""
        with self.lock:
            there = [w for w in sorted(self.shown) if w != but and (lambda r: r and r["desk"] == desk and r["place"] == place)(self.homes.get(w))]
        for w in there:
            self._hide(w)

    # ---- CFG-1449: where each docked window lives — its desktop and place there, kept ----------------------------------------
    def _load_homes(self):
        try:
            with open(os.path.join(self.state_dir, HOMES), encoding="utf-8") as fh:
                raw = json.load(fh)
        except (OSError, ValueError):
            raw = {}
        raw = raw if isinstance(raw, dict) else {}
        homes = {}
        for k, rec in (raw.get("homes") or {}).items() if isinstance(raw.get("homes"), dict) else []:
            h = _home(rec)
            if h and re.match(r"^\d{1,15}$", str(k)):
                homes[int(k)] = h
        gone = [g for g in (_gone(x) for x in (raw.get("gone") if isinstance(raw.get("gone"), list) else [])) if g][-GONE_MAX:]
        seq = max([int(g["key"][1:]) for g in gone] + [0])
        ins = raw.get("insets")
        ins = list(ins) if isinstance(ins, list) and len(ins) == 4 and all(_num(v, 0, 40) for v in ins) else None
        return homes, gone, seq, ins

    def _frame(self, ins):
        """A docked window's frame measured live: used from now on, and kept for the next start when it changed."""
        ins = [round(v) for v in ins]
        self.frame_live = True
        if ins != self.insets:
            self.insets = ins
            self._save_homes()

    def _save_homes(self):
        with self.lock:
            data = {"v": 1, "homes": {str(k): v for k, v in sorted(self.homes.items())}, "gone": self.gone[-GONE_MAX:],
                    **({"insets": list(self.insets)} if self.insets else {})}
            try:
                os.makedirs(self.state_dir, exist_ok=True)
                tmp = os.path.join(self.state_dir, HOMES + ".tmp")
                with open(tmp, "w", encoding="utf-8") as fh:
                    json.dump(data, fh)
                os.replace(tmp, os.path.join(self.state_dir, HOMES))
            except OSError:
                pass

    def _take_panes(self):
        """CFG-1440's record (the windows of the one browser pane): those windows live in the active desktop's first browser
        widget now — or its chat, when it has none — and the record goes."""
        path = os.path.join(self.state_dir, PANES)
        try:
            with open(path, encoding="utf-8") as fh:
                ids = json.load(fh)
        except (OSError, ValueError):
            return
        p = self.places()
        desk, panes = (p.get("desk") if _desk_ok(p.get("desk")) else DEFAULT_DESK), p.get("panes") or []
        for i in ids if isinstance(ids, list) else []:
            if _wid(i) and i not in self.homes:
                self.homes[i] = {"desk": desk, "place": panes[0] if panes else CHAT, "front": False, "urls": [], "active": 0, "title": ""}
                self.listed.add(i)
        self._save_homes()
        try:
            os.remove(path)
        except OSError:
            pass

    def _front(self, win):
        """(under self.lock) that window is its place's front — the one the place shows; every other there is not. True: changed."""
        rec = self.homes.get(win)
        if not rec:
            return False
        changed = not rec["front"]
        for k, r in self.homes.items():
            if r["desk"] == rec["desk"] and r["place"] == rec["place"]:
                self.taken.pop(k, None)   # CFG-1808: that place shows a website now — no window taken there waits to be shown
            if k != win and r["front"] and r["desk"] == rec["desk"] and r["place"] == rec["place"]:
                r["front"], changed = False, True
        for g in self.gone:
            h = g["home"]
            if h["front"] and h["desk"] == rec["desk"] and h["place"] == rec["place"]:
                h["front"], changed = False, True
        rec["front"] = True
        return changed

    def move(self, win, desk, place):
        """His drag: the window lives in that place now, and is its front."""
        with self.lock:
            rec = self.homes.get(win)
            if rec is None:
                return False
            rec["desk"], rec["place"] = desk, place
            self._front(win)
        self._save_homes()
        return True

    def _drop(self, pick):
        """(under self.lock) the homes and the gone websites pick(home) chooses go → the live windows among them."""
        wins = [k for k, r in self.homes.items() if pick(r)]
        for k in wins:
            self.homes.pop(k, None)
            self.fresh.pop(k, None)
        self.gone = [g for g in self.gone if not pick(g["home"])]
        return wins

    def _close(self, pick, route):
        """Q-1449-REMOVE "Close them": those windows' tabs are closed through the extension (every tab: Chrome closes the window
        with its last one), their homes go; how many live windows that was."""
        with self.lock:
            wins = self._drop(pick)
            tabs = [t["id"] for w in self.wins if w["id"] in wins for t in w["tabs"]]
            self._set_mirror([w for w in self.wins if w["id"] not in wins], self.current)   # their buttons go at once
            self.listed -= set(wins)
        for w in wins:
            self.shown.discard(w)
        self._save_homes()
        if tabs and self.hands.connected():
            # CFG-1630: every close AFOS sends is one line (route: place = a widget removed, desk = a desktop deleted)
            self.hands.log({"kind": "dock-close", "route": route, "tabs": len(tabs[:TABS_MAX])})
            self._relay({"cmd": "dock.close", "tabs": tabs[:TABS_MAX]})
        return len(wins)

    def close_place(self, desk, place):
        """A browser widget removed (its ✕, a session through the API): its websites close — nothing goes to the chat."""
        return self._close(lambda r: r["desk"] == desk and r["place"] == place, "place")

    def close_desk(self, desk):
        """A desktop deleted: the websites that lived there close."""
        return self._close(lambda r: r["desk"] == desk, "desk")

    def move_place(self, desk, place, to):
        """A browser widget dragged onto the chat (his drag): its websites live in the chat now — the chat's front stays."""
        with self.lock:
            live = [r for r in self.homes.values() if r["desk"] == desk and r["place"] == place]
            for r in [*live, *(g["home"] for g in self.gone if g["home"]["desk"] == desk and g["home"]["place"] == place)]:
                r["place"], r["front"] = to, False
        self._save_homes()
        return len(live)

    def rehome_place(self, desk, place, to):
        """CFG-1715: a browser widget became a chat widget in its place (aos/layout.py browser_to_chat): its websites — the
        docked ones and the sleeping ones — live in the chat widget now, the same windows on the screen, each place's front kept."""
        with self.lock:
            live = [r for r in self.homes.values() if r["desk"] == desk and r["place"] == place]
            for r in [*live, *(g["home"] for g in self.gone if g["home"]["desk"] == desk and g["home"]["place"] == place)]:
                r["place"] = to
        self._save_homes()
        return len(live)

    # ---- the docked windows hidden and shown by Windows (CFG-1389) -----------------------------------------------------
    def _title(self):
        return self.last[1] if self.last else OWNER_DEFAULT

    def _hwnd(self, win):
        """A docked window's handle: the owner step's — or, a restarted server, looked up once per window: with one docked
        window, the one docked browser window Windows knows (a Chrome browser frame another Chrome window owns: only AFOS makes
        those; two, or none: no handle, minimized as before); with several (CFG-1401 part 2), which handle is which cannot be
        told that way — the window's own marker page tells it (_reown). Never by the AFOS window's title: that is its active
        tab's, and a hide comes exactly when another of its tabs is in front."""
        if not self.windows or not _wid(win):
            return None
        if self.hwnds.get(win):
            return self.hwnds[win]
        if win in self.looked or win in self.adopting:
            return None
        self.looked.add(win)
        with self.lock:
            n = len(self.wins)
        if n > 1:
            if self.owner:
                self._reown(win, hidden=None)
            return self.hwnds.get(win)
        r = self.windows.call({"cmd": "docked"})
        hs = [h for h in (r.get("windows") or []) if isinstance(h, str) and HWND_RX.match(h)] if r.get("ok") is True else []
        if not hs and r.get("ok") is True and self.owner:
            # CFG-1626 (2026-12-20): no docked window is owned by AFOS — one opened while the owner helper could not run stays
            # unowned and falls behind AFOS on every click; own it again through its marker page, as after a browser restart
            self._reown(win, hidden=None)
            return self.hwnds.get(win)
        if len(hs) != 1:
            return None
        self.hwnds[win], self.hidden[win] = hs[0], None
        return hs[0]

    def _forget(self, win):
        self.hwnds.pop(win, None)
        self.hidden.pop(win, None)

    def _win(self, verb, win):
        """dockhide / dockshow of that docked window through the helper, which first checks the handle is still a docked browser
        window; one that is not is forgotten. True when Windows did it."""
        h = self._hwnd(win)
        if not h:
            return False
        r = self.windows.call({"cmd": verb, "hwnd": h})
        if r.get("ok") is True:
            self.hidden[win] = verb == "dockhide"
            return True
        if r.get("gone") is True:
            self._forget(win)
        return False

    def _win_show(self, win):
        if self.hidden.get(win) is not False:   # hidden by Windows, or not known (a restarted server): shown; else nothing to do
            self._win("dockshow", win)

    def _content(self, g, title, fresh=False):
        """Where the AFOS page starts in its window, measured on Windows — again only when the page's inner size changed (or
        the extension found the window's size changed since: fresh), never on a pure move; a failed measurement is kept for
        that size too (PowerShell takes seconds), and the extension infers instead."""
        if not self.measurer:
            return None
        key = (g["inner"]["width"], g["inner"]["height"])
        if fresh or not self.content or self.content["key"] != key:
            hint = {"width": round(key[0] * self.zoom), "height": round(key[1] * self.zoom)}
            h = self.hwnds.get(self.current)
            r = self.measurer.measure(title, hint, dock=h)   # and the shown docked window's frame, once it has one
            # dock: the handle the frame was measured with (CFG-1597: none yet after an AFOS restart — measured again once known)
            self.content = dict(r, key=key, dock=h) if r.get("ok") is True else {"key": key, "ok": False, "dock": h}
            if isinstance(r.get("insets"), list):
                self._frame(r["insets"])
        return self.content if self.content.get("ok") else None

    @staticmethod
    def _with_content(cmd, c):
        return {**cmd, "content": {k: c[k] for k in ("dx", "dy", "width", "height")}} if c else cmd

    def _placed(self, cmd, g, title):
        """A dock.show with the measured content origin; when the extension says the AFOS window's size changed since the
        measurement (stale), measured again and shown again once (a plain show: the tab is open by now)."""
        self.last = (g, title)
        c = self._content(g, title)
        r = self._relay(self._with_content(cmd, c))
        if c and isinstance(r.get("geom"), dict) and r["geom"].get("stale") is True:
            c = self._content(g, title, fresh=True)
            win = cmd.get("win") if _wid(cmd.get("win")) else r.get("window") if _wid(r.get("window")) else None
            r2 = self._relay(self._with_content({"cmd": "dock.show", **g, **({"win": win} if win is not None else {}), "keep": True}, c))
            r = {**r, "geom": r2.get("geom")} if r2.get("ok") is True else r
        return r

    def _settle(self, window=None, wait=True):
        """A new docked window, settled: its frame (and the page) measured again; placed again — on its own slot — when the
        frame changed. wait: False for a window that is not new (CFG-1597), nothing to settle."""
        if not self.measurer or not self.last or not self.hands.connected():
            return
        if wait:
            time.sleep(self.settle_s)
        title = self.last[1]
        g = self.geo.get(window) or self.last[0]
        before = self.insets
        c = self._content(g, title, fresh=True)
        if self.insets != before:
            self._relay(self._with_content({"cmd": "dock.show", **g, **({"win": window} if window is not None else {}), "keep": True}, c))

    def _relay(self, cmd):
        """One verb to the extension, the measured frame along; a placement it reports goes into the hands log."""
        if self.insets and cmd.get("cmd") == "dock.show":
            cmd = {**cmd, "insets": self.insets}
        with self.relay_lock:   # one at a time: two quick opens never make two windows
            r = self.hands.relay(cmd)
        r = r if isinstance(r, dict) else {"ok": False}
        line = geom_line(r.get("geom"))
        if line:
            if _num(line.get("zoom"), 0.1, 10):
                self.zoom = line["zoom"]
            c = self.content if "content" in cmd and self.content and self.content.get("ok") else None
            if c:   # what was measured, beside what Chrome reported and did
                line["content"] = {"dx": c["dx"], "dy": c["dy"], "rect": c["rect"], "scale": c["scale"]}
            self.hands.log(line)
        return r

    def _adopt(self, marker, title, tab, url, window=None):
        """The helper makes AFOS the new window's owner (and measures its frame); then the site loads — also when it failed. A
        window another website replaced on the screen while PowerShell ran is hidden by Windows now (CFG-1401 part 2)."""
        try:
            self._owned(self.owner.adopt(marker, title), window, hidden=False)
        finally:
            self.adopting.discard(window)
        if isinstance(tab, int) and self.hands.connected():
            with self.relay_lock:
                self.hands.relay({"cmd": "dock.go", "tab": tab, "url": url})
        if window is not None and window not in self.shown and self.hwnds.get(window):
            self._hide(window)   # another website took its place while PowerShell ran (CFG-1449: only its own place's)
        elif self.hwnds.get(window):
            self._settle(window)

    def _owned(self, r, window, hidden=False):
        """What the owner step found: the window's invisible frame, its handle (for that extension window; hidden: whether
        Windows has it hidden, None for not known), what it locked (one "dock-owner" line, words only — CFG-1399); the Windows
        helper started now, not at his first tab switch."""
        if r.get("ok") is not True:
            return
        ins = r.get("insets")
        if isinstance(ins, list) and len(ins) == 4 and all(_num(v, 0, 40) for v in ins):
            self._frame(ins)
        if isinstance(r.get("popup"), str) and HWND_RX.match(r["popup"]):
            self.hwnds[window], self.hidden[window] = r["popup"], hidden
            if self.windows:
                self.windows.call({"cmd": "alive", "hwnds": [r["popup"]]})
        locked = r.get("locked") if isinstance(r.get("locked"), list) else []
        self.hands.log({"kind": "dock-owner", "transitions": "off" if r.get("transitions") == "off" else "unchanged",
                        "locked": [x for x in LOCKS if x in locked]})

    def _reown(self, window, hidden=False, take=False):
        """CFG-1388: a window found again after a browser restart has a new, unowned handle — its marker page comes to its
        front for a moment, the owner step finds it by that title and makes AFOS its owner again, the marker page goes. CFG-1401
        part 2: also how a restarted server tells which handle is which of several docked windows (hidden: None — not known);
        one of those AFOS does not show is hidden by Windows. CFG-1808 (the owner 2026-12-29: "take back it's old windows after a
        crash or new windows started from the already pseudo-embedded browser, just not hide them"; "Always inside it's source
        widget"): a window taken back (take) is never hidden here — was: hidden at once, so the window he had just restored
        from inside a docked browser vanished; the page shows it in its widget (taken)."""
        marker, title = MARK + secrets.token_hex(6), self._title()
        with self.relay_lock:
            m = self.hands.relay({"cmd": "dock.mark", "marker": marker, "win": window})
        if m.get("ok") is not True or not _wid(m.get("tab")):
            return
        try:
            r = self.owner.adopt(marker, title)
        finally:
            with self.relay_lock:
                self.hands.relay({"cmd": "dock.unmark", "tab": m["tab"]})
        self._owned(r, window, hidden=hidden)
        if not take and window not in self.shown and self.hwnds.get(window) and self.hidden.get(window) is not True:
            self._win("dockhide", window)

    def page_line(self, page):
        """The context a chat line typed on the browser tab carries to the Coordinator (the DEV: "how would i tell you in afos that
        you should fill out a form on the page i am viewing right now?"): the docked Chrome tab he views, from the mirror (never the
        page's word) — CFG-1441 (the user: "also when i tell the chat to look at a paper or page and close the tab afterwards, if i
        see that correctly it would be gone and unfindable because you seem to put internal id into the context instead of url"):
        its full address (without the #fragment the mirror never keeps), so the page stays findable after he closed the tab,
        and its id, the hands broker's, for the hands — never its title (the user: "full url yes, title no, why would the title
        be required to identify an url??? why make wasteful choices with no benefit at all???"). Nothing in it can end the line
        early: brackets in the address are percent-encoded; None for anything that is not one of the docked tabs."""
        tab = page.get("tab") if isinstance(page, dict) else None
        if not isinstance(tab, int) or isinstance(tab, bool):
            return None
        with self.lock:
            t = next((x for x in self.tabs if x["id"] == tab), None)
        if t is None:
            return None
        hands = f"(the docked browser's tab {tab} — the hands act there: tools/hands.py read {tab})"
        if not t["url"]:
            return f"[AFOS: he is looking at his new-tab page {hands}]"
        url = urllib.parse.quote(t["url"], safe=":/?#&=%+@,;!$'()*~.-_")   # [ ] " and the like percent-encoded; the rest as it is
        return f"[AFOS: he is looking at {url} {hands}]"

    # ---- what the extension reports -----------------------------------------------------------------------------------
    def _set_mirror(self, wins, current):
        """(under self.lock) the docked windows now; current only when it is one of them."""
        self.wins = wins[:WINS_MAX]
        self.tabs = [t for w in self.wins for t in w["tabs"]][:TABS_MAX]
        self.current = current if any(w["id"] == current for w in self.wins) else None

    @staticmethod
    def _window(w):
        if not isinstance(w, dict) or not _wid(w.get("id")) or not isinstance(w.get("tabs"), list):
            return None
        return {"id": w["id"], "tabs": [t for t in (_tab(x) for x in w["tabs"][:TABS_MAX]) if t], "max": w.get("max") is True,
                "relinked": w.get("relinked") is True, "was": w.get("was") if _wid(w.get("was")) and w.get("relinked") is True else None,
                "from": w.get("from") if _wid(w.get("from")) and w.get("from") != w["id"] else None}   # CFG-1808: opened from that docked window

    def _since(self):
        return getattr(self.hands, "since", None)   # when the paired extension paired: a new pairing, a new browser session maybe

    def _lose(self, win, now, since):
        """(under self.lock) a window that left the mirror: its home kept a moment — gone (CFG-1449)."""
        rec = self.homes.pop(win, None)
        self.fresh.pop(win, None)
        if rec is not None:
            self.hands.log({"kind": "dock-lost", "win": win})   # CFG-1630: when the browser stopped listing it, on record
            self.seq += 1
            self.gone.append({"key": f"z{self.seq}", "was": win, "state": "gone", "at": now, "since": since, "hold": GONE_HOLD, "home": rec})

    def _claim(self, w):
        """(under self.lock) a window no home knows: the one the extension found again for a lost one (was), or — an older
        extension — the one gone window with exactly its tabs' addresses; CFG-1808: a new window opened from a docked browser
        (from) — that window's widget; else (a window from before CFG-1449) the active desktop's chat, where every website lived
        then. A widget no longer on the active desktop: its chat (CFG-1808: still shown — never in no place at all)."""
        pick = None
        if w["was"] is not None:
            pick = next((g for g in reversed(self.gone) if g["was"] == w["was"]), None)
        if pick is None and w["relinked"]:
            urls = _shape(w)[0]
            hits = [g for g in self.gone if urls and g["home"]["urls"] == urls]
            pick = hits[0] if len(hits) == 1 else None
        if pick is not None:
            self.gone = [g for g in self.gone if g is not pick]
            return self._on_desk(pick["home"])
        p, src = self.places(), self.homes.get(w["from"]) if w["from"] is not None else None
        if src is not None:
            return self._on_desk({"desk": src["desk"], "place": src["place"], "front": False, "urls": [], "active": 0, "title": ""})
        return {"desk": p.get("desk") if _desk_ok(p.get("desk")) else DEFAULT_DESK, "place": CHAT, "front": False, "urls": [], "active": 0, "title": ""}

    def _on_desk(self, home):
        """CFG-1808: a home on the active desktop whose browser widget is gone: the chat's (not its front) — else as it is."""
        p = self.places()
        desk = p.get("desk") if _desk_ok(p.get("desk")) else DEFAULT_DESK
        if home["desk"] == desk and home["place"] != CHAT and home["place"] not in (p.get("panes") or []):
            return {**home, "place": CHAT, "front": False}
        return home

    def _age(self, pending, mirror):
        """(under self.lock) what became of the windows that left the mirror. Gone: forgotten once the link stayed up GONE_HOLD
        after (he closed it); kept while no browser is paired (a quitting browser); after a new pairing, waiting when the
        extension still waits for it (pending), else forgotten — or, an extension that says nothing of pending, kept
        RELINK_HOLD more for its addresses. Waiting: asleep (ready to be reopened) once the extension no longer waits. True when
        anything changed."""
        now, since, up, changed, keep = self.clock(), self._since(), self.hands.connected(), False, []
        for g in self.gone:
            if g["state"] == "gone":
                if mirror and pending is not None and g["was"] in pending:
                    g["state"], changed = "waiting", True
                elif g["since"] != since:
                    if not (mirror and up):
                        keep.append(g)
                        continue
                    changed = True
                    if pending is not None:
                        continue   # the extension does not remember it: he closed it
                    g.update(since=since, at=now, hold=RELINK_HOLD)
                elif up and now - g["at"] >= g["hold"]:
                    changed = True
                    continue
            elif g["state"] == "waiting" and mirror and pending is not None and g["was"] not in pending:
                g["state"], changed = "asleep", True
            keep.append(g)
        self.gone = keep[-GONE_MAX:]
        return changed

    def _homes_from(self, wins, current, pending, shown):
        """(under self.lock) CFG-1449: every listed window keeps (or finds again) its home; the windows that left go; → changed."""
        ids, now, since = {w["id"] for w in wins}, self.clock(), self._since()
        for x in sorted((self.listed - ids) & set(self.homes)):
            self._lose(x, now, since)
        for w in wins:   # found again under a new id: the home of the id it had — never the record of another window with its id
            rec = self.homes.get(w["id"])
            if w["relinked"] and rec is not None and (w["was"] not in (None, w["id"]) or rec["urls"] != _shape(w)[0]):
                self._lose(w["id"], now, since)
        for w in wins:
            if w["id"] not in self.homes:
                self.homes[w["id"]] = self._claim(w)
            rec, (urls, act, title) = self.homes[w["id"]], _shape(w)
            if urls or title:
                rec["urls"], rec["active"], rec["title"] = urls, act, title
            self.fresh.pop(w["id"], None)
        for x, at in list(self.fresh.items()):   # opened, never listed: no home after FRESH_S
            if now - at > FRESH_S:
                self.homes.pop(x, None)
                del self.fresh[x]
        self.listed = ids
        self._mark_taken(wins, ids)
        if shown is not None:   # an AFOS restart: what the extension shows (0.13), else the one it shows
            self.shown = set(shown) & ids
        self.shown &= ids | set(self.fresh)
        self._age(pending, mirror=True)
        return True

    def _mark_taken(self, wins, ids):
        """(under self.lock) CFG-1808: each window the extension took back now (relinked, or from a docked browser) is marked for
        the page, in the order reported — the page shows it in its widget; a window that left the mirror loses its mark."""
        self.taken = {k: v for k, v in self.taken.items() if k in ids}
        for w in wins:
            if w["relinked"] or w["from"] is not None:
                self.take_seq += 1
                self.taken[w["id"]] = self.take_seq

    def event(self, msg):
        """dock.tabs {windows: [{id, tabs[, max][, relinked][, was]}], current[, shown][, pending]}: every docked window's tabs
        now (CFG-1401 part 2: one window per AFOS website tab), which one AFOS showed last, which is pseudo-maximized (CFG-1409);
        an extension before 0.10 says {window, tabs[, relinked]} for its one window. A window found again after a browser
        restart is owned again (CFG-1388) and keeps its home (CFG-1449: was — the id it had; pending — the windows the
        extension still waits for; shown — the windows it shows, read once after an AFOS restart). dock.snap: the extension put
        the window back (CFG-1399) or toggled its pseudo-maximize (CFG-1409) — one "dock-snap" line of numbers. Anything else:
        nothing."""
        if isinstance(msg, dict) and msg.get("event") == "dock.snap":
            return self._snapped(msg)
        if not isinstance(msg, dict) or msg.get("event") != "dock.tabs":
            return
        if isinstance(msg.get("windows"), list):
            wins = [w for w in (self._window(x) for x in msg["windows"][:WINS_MAX]) if w]
            current = msg.get("current") if _wid(msg.get("current")) else None
        elif isinstance(msg.get("tabs"), list):   # the one-window extension (0.9)
            window = msg.get("window") if _wid(msg.get("window")) else None
            wins = [self._window({"id": window, "tabs": msg["tabs"], "relinked": msg.get("relinked")})] if window is not None else []
            current = window
        else:
            return
        ids = {w["id"] for w in wins}
        pending = [x for x in msg["pending"] if _wid(x)] if isinstance(msg.get("pending"), list) else None
        shown = None
        if not self.shown_known:   # the first mirror after an AFOS start: what is on the screen now
            shown = [x for x in msg["shown"] if _wid(x)] if isinstance(msg.get("shown"), list) else ([current] if current is not None else [])
            self.shown_known = True
        with self.lock:
            self._set_mirror([{k: w[k] for k in ("id", "tabs", "max")} for w in wins], current)
            self._homes_from(wins, current, pending, shown)
        self._save_homes()
        for gone in [x for x in self.hwnds if x not in ids]:   # closed: its handle is no window's any more
            self._forget(gone)
        self.looked &= ids
        for w in wins:
            if w["relinked"] or w["from"] is not None:   # a new, unowned handle (CFG-1808: also a window opened from a docked one)
                self._forget(w["id"])
                self.looked.discard(w["id"])
                if self.owner:
                    win = w["id"]
                    # never in the broker's reader thread: the relays wait for its answers; taken back: never hidden (CFG-1808)
                    self.spawn(lambda win=win: self._reown(win, take=True))

    def _snapped(self, msg):
        frm, to, state = _rect(msg.get("from")), _rect(msg.get("to")), msg.get("state")
        if not frm or state not in STATES:
            return
        line = {"kind": "dock-snap", "from": frm, "state": state}
        if to:
            line["to"] = to
        if isinstance(msg.get("max"), bool):   # CFG-1409: his maximize toggled AFOS's pseudo-maximize — which way
            line["max"] = msg["max"]
        if msg.get("gaveUp") is True:
            line["gave_up"] = True
        self.hands.log(line)
