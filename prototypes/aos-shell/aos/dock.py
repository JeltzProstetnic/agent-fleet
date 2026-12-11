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
keeps it; a window the mirror listed and then lost is gone from it; the pane removed: every window is the chat's again."""
import json
import math
import os
import re
import secrets
import subprocess
import threading
import time
import urllib.parse

from . import websites
from .version import TITLE

RETIRED = "dock.json"   # the first build's per-site record: its closed sites must never come back (the DEV)
PANES = "dock-panes.json"   # CFG-1440: the docked windows that live in the browser's pane (their ids)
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
            argv = ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
                    self.winpath(self.script), *args]
            rc, out, err = self.runner(argv, cwd="/mnt/c", timeout=HELPER_TIMEOUT)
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
    def __init__(self, state_dir, hands, owner=None, measurer=None, spawn=None, windows=None):
        self.hands, self.owner, self.measurer = hands, owner, measurer
        self.windows = windows   # the persistent Windows helper (aos/office.Driver): hide / show a docked window (CFG-1389)
        self.spawn = spawn or (lambda f: threading.Thread(target=f, daemon=True).start())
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
        # CFG-1440: the windows that live in the browser's pane; the windows the mirror listed last (one listed and then lost is
        # closed — one just opened and not listed yet keeps its place; the kept ones count as listed: the first mirror after a
        # restart drops those that closed meanwhile, as a browser's window ids start over)
        self.state_dir, self.panes = state_dir, self._load_panes(state_dir)
        self.listed = set(self.panes)
        hands.on_dock = self.event
        try:
            os.remove(os.path.join(state_dir, RETIRED))   # the per-site record of the first build (sites he closed)
        except OSError:
            pass

    def view(self):
        with self.lock:
            wins = [{"id": w["id"], "tabs": [dict(t) for t in w["tabs"]], "max": w["max"], **({"pane": True} if w["id"] in self.panes else {})}
                    for w in self.wins]
            tabs, current = [dict(t) for t in self.tabs], self.current
        return {"tabs": tabs, "windows": wins, "current": current, "window": bool(wins), "paired": self.hands.connected(),
                "insets": self.insets}

    # ---- the page's verbs ---------------------------------------------------------------------------------------------
    def open(self, url, geo, owner_title=None, pane=False):
        """A website (url; "" = his new-tab page) in a docked window of its own (CFG-1401 part 2, the DEV Q-1401-WINDOWS "One window
        per AFOS tab"), created over the slot — on Windows on its marker page first, adopted by the helper, then the site; the
        website shown before steps aside first (hidden by Windows, CFG-1389). pane: it lives in the browser's pane (CFG-1440)."""
        if url != "" and not websites.valid_url(url):
            return {"ok": False, "error": BAD_URL}
        g = valid_geo(geo)
        if g is None:
            return {"ok": False, "error": BAD_GEO}
        if not self.hands.connected():
            return {"ok": False, "error": NO_EXTENSION}
        marker = MARK + secrets.token_hex(6) if self.owner else None
        title = owner_title if isinstance(owner_title, str) and TITLE_RX.match(owner_title) else OWNER_DEFAULT
        aside = self._step_aside(self.current)
        r = self._placed({"cmd": "dock.show", "open": url, **g, **({"marker": marker} if marker else {}),
                          **({"minimize": False} if aside else {})}, g, title)
        if r.get("ok") is not True:
            return {"ok": False, "error": str(r.get("error") or "the browser did not open it")[:200]}
        window = r.get("window") if _wid(r.get("window")) else None
        if window is not None:
            self.current = window
            if pane is True and r.get("created") is True:
                self._home(window, True)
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

    def op(self, body):
        """POST /api/dock {op: show|hide|close|home} → (status, answer); open is App.dock_op's (the address)."""
        op = body.get("op") if isinstance(body, dict) else None
        if op == "home":   # CFG-1440: a docked window moves into the browser's pane (pane: true) or back to the chat's tab row
            win, pane = body.get("win"), body.get("pane")
            with self.lock:
                known = _wid(win) and (win == self.current or any(w["id"] == win for w in self.wins))
            if not known or not isinstance(pane, bool):
                return 400, {"ok": False, "error": "a docked window and where it lives, please"}
            self._home(win, pane)
            return 200, {"ok": True}
        if op == "show":
            g, tab, win = valid_geo(body), body.get("tab"), body.get("win")
            if g is None or ("tab" in body and not _wid(tab)) or ("win" in body and not _wid(win)):
                return 400, {"ok": False, "error": BAD_GEO}
            owner = body.get("owner")
            return 200, self._show(g, tab, owner if isinstance(owner, str) and TITLE_RX.match(owner) else OWNER_DEFAULT, win=win)
        if op == "hide":
            if self._win("dockhide", self.current):   # hidden by Windows: no minimize, so no caption stub (CFG-1389)
                if self.hands.connected():
                    self._relay({"cmd": "dock.hide", "minimize": False})
            elif self.hands.connected():
                self._relay({"cmd": "dock.hide"})
            return 200, {"ok": True}
        tabs = body.get("tabs") if op == "close" else None
        if not isinstance(tabs, list) or not 0 < len(tabs) <= TABS_MAX or not all(isinstance(t, int) and not isinstance(t, bool) for t in tabs):
            return 400, {"ok": False, "error": "unknown action"}
        if not self.hands.connected():
            return 200, {"ok": True}
        r = self._relay({"cmd": "dock.close", "tabs": tabs})
        return 200, {"ok": r.get("ok") is True}

    def _show(self, g, tab, title=OWNER_DEFAULT, win=None):
        """The website AFOS shows (win: another one's window, his click on its AFOS tab — the one shown steps aside first),
        placed by the extension, then shown by Windows."""
        if not self.hands.connected():
            return {"ok": False, "error": NO_EXTENSION}
        target = win if win is not None else self.current
        aside = win is not None and self.current is not None and win != self.current and self._step_aside(self.current)
        r = self._placed({"cmd": "dock.show", **g, **({"win": win} if win is not None else {}), **({"tab": tab} if tab is not None else {}),
                          **({"minimize": False} if aside else {})}, g, title)
        if r.get("gone") is True:   # he closed that window while nothing listened: its button goes, never a new window
            with self.lock:
                self._set_mirror([w for w in self.wins if w["id"] != target], None)
            return {"ok": False, "gone": True, "error": "the docked window is closed"}
        if r.get("ok") is not True:
            return {"ok": False, "error": str(r.get("error") or "the browser did not show it")[:200]}
        if _wid(r.get("window")):
            self.current = r["window"]
        elif win is not None:
            self.current = win
        self._win_show(self.current)   # placed while still hidden; now Windows shows it (CFG-1389)
        return {"ok": True}

    # ---- CFG-1440: where each docked window lives — the chat's tab row, or the browser's pane ---------------------------------
    @staticmethod
    def _load_panes(state_dir):
        try:
            with open(os.path.join(state_dir, PANES), encoding="utf-8") as fh:
                ids = json.load(fh)
        except (OSError, ValueError):
            return set()
        return {i for i in ids if _wid(i)} if isinstance(ids, list) else set()

    def _save_panes(self):
        try:
            os.makedirs(self.state_dir, exist_ok=True)
            tmp = os.path.join(self.state_dir, PANES + ".tmp")
            with open(tmp, "w", encoding="utf-8") as fh:
                json.dump(sorted(self.panes), fh)
            os.replace(tmp, os.path.join(self.state_dir, PANES))
        except OSError:
            pass

    def _home(self, win, pane):
        with self.lock:
            before = set(self.panes)
            if pane:
                self.panes.add(win)
            else:
                self.panes.discard(win)
            changed = self.panes != before
        if changed:
            self._save_panes()

    def unpane(self):
        """The browser's pane left the desk: every docked window is the chat's again."""
        with self.lock:
            changed, self.panes = bool(self.panes), set()
        if changed:
            self._save_panes()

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

    def _step_aside(self, win):
        """The website AFOS showed, before another one comes: hidden by Windows (True — the extension is told minimize: false), or
        not (False: no handle — the extension minimizes it)."""
        if win is None:
            return False
        return self.hidden.get(win) is True or self._win("dockhide", win)

    def _content(self, g, title, fresh=False):
        """Where the AFOS page starts in its window, measured on Windows — again only when the page's inner size changed (or
        the extension found the window's size changed since: fresh), never on a pure move; a failed measurement is kept for
        that size too (PowerShell takes seconds), and the extension infers instead."""
        if not self.measurer:
            return None
        key = (g["inner"]["width"], g["inner"]["height"])
        if fresh or not self.content or self.content["key"] != key:
            hint = {"width": round(key[0] * self.zoom), "height": round(key[1] * self.zoom)}
            r = self.measurer.measure(title, hint, dock=self.hwnds.get(self.current))   # and the shown docked window's frame, once it has one
            self.content = dict(r, key=key) if r.get("ok") is True else {"key": key, "ok": False}
            if isinstance(r.get("insets"), list):
                self.insets = r["insets"]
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
            r2 = self._relay(self._with_content({"cmd": "dock.show", **g}, c))
            r = {**r, "geom": r2.get("geom")} if r2.get("ok") is True else r
        return r

    def _settle(self):
        """A new docked window, settled: its frame (and the page) measured again; placed again when the frame changed."""
        if not self.measurer or not self.last or not self.hands.connected():
            return
        time.sleep(self.settle_s)
        g, title = self.last
        before = self.insets
        c = self._content(g, title, fresh=True)
        if self.insets != before:
            self._relay(self._with_content({"cmd": "dock.show", **g}, c))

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
        if window is not None and window != self.current and self.hwnds.get(window):
            self._win("dockhide", window)
        elif self.hwnds.get(window):
            self._settle()

    def _owned(self, r, window, hidden=False):
        """What the owner step found: the window's invisible frame, its handle (for that extension window; hidden: whether
        Windows has it hidden, None for not known), what it locked (one "dock-owner" line, words only — CFG-1399); the Windows
        helper started now, not at his first tab switch."""
        if r.get("ok") is not True:
            return
        ins = r.get("insets")
        if isinstance(ins, list) and len(ins) == 4 and all(_num(v, 0, 40) for v in ins):
            self.insets = [round(v) for v in ins]
        if isinstance(r.get("popup"), str) and HWND_RX.match(r["popup"]):
            self.hwnds[window], self.hidden[window] = r["popup"], hidden
            if self.windows:
                self.windows.call({"cmd": "alive", "hwnds": [r["popup"]]})
        locked = r.get("locked") if isinstance(r.get("locked"), list) else []
        self.hands.log({"kind": "dock-owner", "transitions": "off" if r.get("transitions") == "off" else "unchanged",
                        "locked": [x for x in LOCKS if x in locked]})

    def _reown(self, window, hidden=False):
        """CFG-1388: a window found again after a browser restart has a new, unowned handle — its marker page comes to its
        front for a moment, the owner step finds it by that title and makes AFOS its owner again, the marker page goes; one AFOS
        does not show is hidden by Windows at once (Chrome restored them all on the screen). CFG-1401 part 2: also how a
        restarted server tells which handle is which of several docked windows (hidden: None — not known)."""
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
        if window != self.current and self.hwnds.get(window) and self.hidden.get(window) is not True:
            self._win("dockhide", window)

    def page_line(self, page):
        """The context a chat line typed on the browser tab carries to the Coordinator (the DEV: "how would i tell you in afos that
        you should fill out a form on the page i am viewing right now?"): the docked Chrome tab he views — its id is the hands
        broker's tab id — and its host, from the mirror (never the page's word); None for anything that is not one of them."""
        tab = page.get("tab") if isinstance(page, dict) else None
        if not isinstance(tab, int) or isinstance(tab, bool):
            return None
        with self.lock:
            t = next((x for x in self.tabs if x["id"] == tab), None)
        if t is None:
            return None
        host = urllib.parse.urlsplit(t["url"]).hostname if t["url"] else None
        return (f"[AFOS: he is looking at the docked browser's tab {tab} ({host or 'his new-tab page'}) — "
                f"the hands act there: tools/hands.py read {tab}]")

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
                "relinked": w.get("relinked") is True}

    def event(self, msg):
        """dock.tabs {windows: [{id, tabs[, max][, relinked]}], current}: every docked window's tabs now (CFG-1401 part 2: one
        window per AFOS website tab — the chat's website buttons), which one AFOS shows, which is pseudo-maximized (CFG-1409);
        an extension before 0.10 says {window, tabs[, relinked]} for its one window. A window found again after a browser
        restart is owned again (CFG-1388). dock.snap: the extension put the window back (CFG-1399) or toggled its
        pseudo-maximize (CFG-1409) — one "dock-snap" line of numbers. Anything else: nothing."""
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
        with self.lock:
            self._set_mirror([{k: w[k] for k in ("id", "tabs", "max")} for w in wins], current)
            gone = (self.listed - ids) & self.panes   # CFG-1440: a pane's window the mirror listed and lost is closed
            self.panes -= gone
            self.listed = ids
        if gone:
            self._save_panes()
        for gone in [x for x in self.hwnds if x not in ids]:   # closed: its handle is no window's any more
            self._forget(gone)
        self.looked &= ids
        for w in wins:
            if w["relinked"]:   # a new, unowned handle
                self._forget(w["id"])
                self.looked.discard(w["id"])
                if self.owner:
                    win = w["id"]
                    self.spawn(lambda win=win: self._reown(win))   # never in the broker's reader thread: the relays wait for its answers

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
