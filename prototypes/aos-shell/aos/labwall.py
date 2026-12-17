"""A lab's display server on the desk (UN-128, CFG-1313): the brain and the wiring widgets. The DEV ~20:4x 2026-12-05, verbatim
(about his research project's desktop): "... needs the brain visualizatoin as a widget instead of whatsnext and wiring diagram 3d
graphs tabbed instead of people." Answered ~20:5x: the brain = the display server's wall (`/`: the running-or-not band and the
latest brain render, labelled live or recording); the wiring = every exported viewer (`/viewer/*.html`), newest first, a new
export a new tab by itself; the lab keeps its display server on, AFOS only shows it, with a note while it is off.

- Two widget kinds, placed, moved, sized and closed like website widgets (learned.json `__lab__`: lab-brain-<n>,
  lab-wiring-<n>); the picker makes new ones (CFG-1205: duplicates allowed). They exist only where the installation names a
  display server: the overlay's `lab` part ({"url", "desk", "name"}) or Config.lab_url — the public AFOS names none.
- The browser never talks to the display server: AFOS proxies it under /lab/<token>/ (the CFG-1313 design note under
  docs/design/). Moving AFOS to another machine changes the address here (a tunnel or a LAN bind
  where the display server runs), not the page. Only `/`, `/state.json`, `/viewer/<name>.html` and `/live/<name>.html` pass;
  the viewers' addresses in state.json are rewritten under the token. The proxied pages run sandboxed (an opaque origin: no
  AFOS API, no page around them); their own poll of state.json needs CORS, and only the token — random, in memory, handed to
  the page through /api/state — makes it readable: state.json carries the last log lines of every tmux session there.
- Every state.json read registers a viewer with the display server (a run's publisher spends work while someone watches), so
  the server reads it only while the active desktop holds a lab widget, and caches it a few seconds.
- The desktop the overlay names ("desk") gets the swap once (seed): the brain in What's next's place and height, the wiring in
  People's; What's next and People are closed, so the picker brings them back.
"""
import http.client
import json
import re
import secrets
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

from aos import overlay

KINDS = ("brain", "wiring")
PICKS = {"lab:brain": "brain", "lab:wiring": "wiring"}   # the picker's entries → the kind they make
LAB_ID = re.compile(r"^lab-(brain|wiring)-\d+$")
KEY, SEED = "__lab__", "__lab_seed__"
SEED_WIRING = "__lab_seed_wiring__"   # CFG-1496: the wiring put into the bottom-left empty widget, once
MAX_LAB = 8
TIMEOUT, TTL, PROXY_TIMEOUT = 2.0, 5.0, 20.0
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,200}\.html")   # a viewer's file name, as the display server exports them
DEFAULT_NAME = "Lab"
UNSET_NOTE = "No lab display server is set up for this AFOS."
DOWN_PAGE = ('<!doctype html><meta charset="utf-8"><title>Display server</title><body style="margin:0;height:100vh;display:flex;'
             'align-items:center;justify-content:center;background:#07080b;color:#7d8598;font:15px system-ui,sans-serif">'
             "The display server is not running.</body>").encode()
SWAP = (("next", "brain"), ("people", "wiring"))   # the widget whose place each kind takes on the lab's desktop
DEFAULT_SIDE = {"projects": "left", "people": "left", "next": "right", "topics": "right", "entertainment": "right"}   # app.js SIDE_DEFAULT


# ---- the installation's display server ----
def settings():
    c = overlay.get("lab", {})
    return c if isinstance(c, dict) else {}


def url_of(cfg_url=""):
    """The display server's address: the Config's, else the overlay's; None where there is none (the public AFOS)."""
    u = cfg_url or settings().get("url") or ""
    p = urllib.parse.urlsplit(u) if isinstance(u, str) else None
    return u.rstrip("/") if p and p.scheme in ("http", "https") and p.hostname else None


def _setting(key, default):
    v = settings().get(key)
    return v.strip() if isinstance(v, str) and v.strip() else default


def name():
    return _setting("name", DEFAULT_NAME)


def desk_name():
    """The desktop that gets the swap: the overlay's, else one named after the lab."""
    return _setting("desk", name())


def titles():
    return {k: f"{name()} {k}" for k in KINDS}


def off_note():
    return f"{name()}'s display server is not running — the brain and the wiring show here again once it is back."


# ---- the widgets in a desktop's learned.json ----
def is_lab_id(k):
    return isinstance(k, str) and bool(LAB_ID.match(k))


def kind_of(k):
    m = LAB_ID.match(k) if isinstance(k, str) else None
    return m.group(1) if m else None


def labs(learned):
    """{widget id: kind} — every entry valid, a hand edit never breaks the desk."""
    w = learned.get(KEY) if isinstance(learned, dict) else None
    return {k: v["kind"] for k, v in w.items() if is_lab_id(k) and isinstance(v, dict) and v.get("kind") == kind_of(k)} \
        if isinstance(w, dict) else {}


def add(learned, kind):
    """(learned, id) with one more widget of that kind, or (learned, None) for an unknown kind or at the cap."""
    have = labs(learned)
    if kind not in KINDS or len(have) >= MAX_LAB:
        return learned, None
    n = 1
    while f"lab-{kind}-{n}" in have:
        n += 1
    wid = f"lab-{kind}-{n}"
    return dict(learned, **{KEY: dict({k: {"kind": v} for k, v in have.items()}, **{wid: {"kind": kind}})}), wid


def without(learned, wid):
    return dict(learned, **{KEY: {k: {"kind": v} for k, v in labs(learned).items() if k != wid}})


# ---- the proxy ----
def upstream(rest):
    """The display server's path for what follows /lab/<token>/, or None: only the four things the wall serves."""
    if not isinstance(rest, str):
        return None
    if rest in ("", "index.html"):
        return "/"
    if rest == "state.json":
        return "/state.json"
    for prefix in ("viewer/", "live/"):
        if rest.startswith(prefix) and NAME.fullmatch(rest[len(prefix):]):
            return "/" + rest
    return None


def _viewer_path(u):
    return isinstance(u, str) and u.startswith("/") and upstream(u[1:]) not in (None, "/", "/state.json")


def rewrite_state(body, base):
    """state.json with every viewer's and the brain's address under the token path (the wall frames them as they are);
    None if it is no state."""
    try:
        st = json.loads(body)
    except (ValueError, UnicodeDecodeError):
        return None
    if not isinstance(st, dict):
        return None
    if isinstance(st.get("viewers"), list):
        st["viewers"] = [dict(v, url=base + v["url"][1:]) if isinstance(v, dict) and _viewer_path(v.get("url")) else v
                         for v in st["viewers"]]
    b = st.get("brain")
    if isinstance(b, dict) and _viewer_path(b.get("url")):
        st["brain"] = dict(b, url=base + b["url"][1:])
    return json.dumps(st).encode()


def recordings(state, base):
    """The wiring's tabs: only wiring-* exported viewers (/viewer/wiring-*.html, a recording), newest first."""
    out = []
    for v in (state or {}).get("viewers") or []:
        if not isinstance(v, dict) or v.get("provenance") != "recording":
            continue
        nm, mtime = v.get("name"), v.get("mtime")
        if not (isinstance(nm, str) and NAME.fullmatch(nm) and v.get("url") == "/viewer/" + nm
                and isinstance(mtime, (int, float)) and not isinstance(mtime, bool)):
            continue
        if not nm.startswith("wiring-"):
            continue
        title = v.get("title") if isinstance(v.get("title"), str) and v["title"].strip() else nm
        out.append({"name": nm, "title": title, "mtime": mtime, "url": base + "viewer/" + nm})
    return sorted(out, key=lambda t: -t["mtime"])


class Display:
    """The lab's display server as AFOS sees it: its state for the widgets (cached TTL seconds) and the proxy."""

    def __init__(self, url, timeout=TIMEOUT, ttl=TTL, clock=time.monotonic):
        self.url, self.timeout, self.ttl, self.clock = url, timeout, ttl, clock
        self.token = secrets.token_urlsafe(18)   # a new one every start; the page gets it through /api/state
        self.base = f"/lab/{self.token}/"
        self._hit, self._lock = None, threading.Lock()

    def token_ok(self, t):
        return isinstance(t, str) and t.isascii() and secrets.compare_digest(t, self.token)

    def get(self, path, timeout):
        """(status, content type, body) of a GET on the display server; OSError when it does not answer."""
        req = urllib.request.Request(self.url + path, headers={"User-Agent": "AFOS"})
        try:
            r = urllib.request.urlopen(req, timeout=timeout)
        except urllib.error.HTTPError as e:
            with e:
                return e.code, e.headers.get("Content-Type", ""), e.read()
        with r:
            return r.status, r.headers.get("Content-Type", ""), r.read()

    def state(self):
        """{up, viewers (the wiring's tabs), note} — read at most once per TTL."""
        with self._lock:
            now = self.clock()
            if self._hit and now - self._hit[0] < self.ttl:
                return self._hit[1]
            try:
                code, _, body = self.get("/state.json", self.timeout)
                st = json.loads(body) if code == 200 else None
            except (OSError, ValueError, http.client.HTTPException):
                st = None
            out = {"up": True, "viewers": recordings(st, self.base), "note": None} if isinstance(st, dict) \
                else {"up": False, "viewers": [], "note": off_note()}
            self._hit = (now, out)
            return out

    def proxy(self, token, rest):
        """(status, content type, body, extra headers) for GET /lab/<token>/<rest>, or None (a 404: wrong token, any other
        path — nothing reaches the display server)."""
        path = upstream(rest) if self.token_ok(token) else None
        if path is None:
            return None
        try:
            code, ctype, body = self.get(path, PROXY_TIMEOUT)
        except (OSError, ValueError, http.client.HTTPException):
            return 502, "text/html; charset=utf-8", DOWN_PAGE, ()
        if code == 404:
            return None
        if code != 200:
            return 502, "text/html; charset=utf-8", DOWN_PAGE, ()
        if path == "/state.json":
            body = rewrite_state(body, self.base)
            return (200, "application/json", body, (("Access-Control-Allow-Origin", "*"),)) if body is not None \
                else (502, "text/html; charset=utf-8", DOWN_PAGE, ())
        if not ctype.startswith("text/html"):
            return 502, "text/html; charset=utf-8", DOWN_PAGE, ()
        return 200, "text/html; charset=utf-8", body, ()


# ---- the swap on the lab's desktop, once ----
def _page_keys(learned):
    """The widgets in the order the page lists them before ranking (app.js columnPlan)."""
    from aos import baskets, chatwidgets, panes, websites
    return [*DEFAULT_SIDE, *learned.get("__empty__", []), *websites.webs(learned), *baskets.drops(learned),
            *panes.panes_of(learned), *chatwidgets.of(learned), *labs(learned)]


def _page_order(learned):
    """The Columns desk's widgets in the order the page draws them: the kept order first, the rest as listed."""
    keys, order = _page_keys(learned), learned.get("__order__") if isinstance(learned.get("__order__"), list) else []
    rank = {k: (order.index(k) if k in order else 100 + i) for i, k in enumerate(keys)}
    return sorted(keys, key=lambda k: rank[k])


def _side(learned, key):
    from aos import layout
    s = (learned.get("__side__") or {}).get(key)
    return s if s in layout.cols_of(learned) else DEFAULT_SIDE.get(key, "right")


def _initial_mosaic(learned):
    """The mosaic's sequence before one is kept (mosaic.js initialOrder of the columns' plan): left, centre, the chat, right."""
    from aos import edges
    hidden = set(learned.get("__hidden__") or [])
    folded = set(edges.edges_of(learned).values())
    shown = [k for k in _page_order(learned) if "area:" + k not in hidden and k not in folded]
    by = lambda c: [k for k in shown if _side(learned, k) == c]   # noqa: E731
    return [*by("left"), *[k for k in by("center") if k != "chat"], "chat", *by("right")]


def seed(learned, did, areas=None):
    """The lab's desktop, once: the brain takes What's next's place (its column, slot, height, mosaic cell and shape, edge
    panel), the wiring People's; What's next and People are closed (the picker brings them back). A desktop that already holds
    a lab widget keeps what it has. The mark stays, so a widget he closes stays closed."""
    from aos import edges, layout
    if not isinstance(learned, dict) or learned.get(SEED):
        return learned
    if labs(learned):
        return dict(learned, **{SEED: 1})
    out = dict(learned)
    new = {}
    for old, kind in SWAP:
        out, new[old] = add(out, kind)
    sides = dict(out.get("__side__") or {})
    heights = dict(out.get("__heights__") or {})
    order = _page_order(out)
    m = layout.mosaic_of(out)
    if not m["order"]:
        m["order"] = _initial_mosaic(out)
    for old, wid in new.items():
        sides[wid] = _side(out, old)
        if old in heights:
            heights[wid] = heights[old]
        order = [wid if k == old else k for k in order if k != wid]
        m["order"] = [wid if k == old else k for k in m["order"] if k != wid]
        if old in m["ratios"]:
            m["ratios"][wid] = m["ratios"][old]
        if old in m["hover"]:
            m["hover"][wid] = m["hover"].pop(old)
        if "cols" in m:
            m["cols"] = [{"id": c["id"], "rows": [[wid if k == old else k for k in r] for r in c["rows"]]} for c in m["cols"]]
        e = edges.edges_of(out)
        if old in e.values():
            out[edges.KEY] = {edge: (wid if w == old else w) for edge, w in e.items()}
    hidden = set(out.get("__hidden__") or []) | {"area:" + old for old, _ in SWAP}
    out.update({"__order__": order, "__side__": sides, "__heights__": heights, "__mosaic__": m, "__hidden__": sorted(hidden), SEED: 1})
    return out


# ---- the wiring into the bottom-left empty widget, once (CFG-1496) ----
def _bottom_left_empty(learned, did):
    """The empty widget where the wiring goes: on the Columns desk the lowest empty widget of the leftmost column (else of any
    column), in the mosaic the last row of its first column (else the last empty widget in its sequence); None without one."""
    from aos import layout
    empties = [e for e in learned.get("__empty__", []) if isinstance(e, str)]
    if not empties:
        return None
    if layout.mode_of(learned, did) == "mosaic":
        m = layout.mosaic_of(learned)
        for c in m.get("cols") or []:
            rows = c.get("rows") or []
            if rows and rows[-1] and rows[-1][0] in empties:
                return rows[-1][0]
            break   # the first column has no empty widget at its bottom
        order = m.get("order") or []
        return next((k for k in reversed(order) if k in empties), empties[-1])
    cols, order = layout.cols_of(learned), _page_order(learned)
    for col in (cols[:1] if cols else []) + [None]:
        here = [e for e in empties if col is None or _side(learned, e) == col]
        if here:
            return max(here, key=order.index)
    return None


def seed_wiring(learned, did, areas=None):
    """CFG-1496 (the owner 2026-12-13: the bottom-left empty widget of the lab's desktop is where the wiring belongs in any case):
    the lab's desktop, once — a desk that holds no wiring widget gets a new one in the place of its bottom-left empty widget (its
    column, slot, height, mosaic cell, shape); a desk that holds one only gets the mark. The mark stays, so a wiring widget he closes
    afterwards stays closed. Without an empty widget nothing changes and no mark is set: the next read with one tries again."""
    from aos import layout
    if not isinstance(learned, dict) or learned.get(SEED_WIRING) or not learned.get(SEED):
        return learned
    if "wiring" in labs(learned).values():
        return dict(learned, **{SEED_WIRING: 1})
    eid = _bottom_left_empty(learned, did)
    if eid is None:
        return learned
    out, wid = add(learned, "wiring")
    if wid is None:
        return learned
    if layout.mode_of(out, did) == "mosaic":
        m = layout.mosaic_of(out)
        order = m["order"] if eid in m["order"] else _initial_mosaic(out)
        body = {"id": eid, "key": wid, "order": order}
    else:   # the desktop's kept order, as the page would post it; the page's full list when it does not list the empty widget yet
        kept = out.get("__order__")
        body = {"id": eid, "key": wid, "order": kept if isinstance(kept, list) and eid in kept else _page_order(out), "side": _side(out, eid)}
    ok, out = layout.fill_widget(out, body, areas or {}, did)
    return dict(out, **{SEED_WIRING: 1}) if ok else learned
