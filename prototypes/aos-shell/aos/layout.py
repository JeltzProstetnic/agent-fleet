"""The desk's grid as the user shapes it while holding Ctrl (UN-073): the column each widget sits in, the up/down order,
the column widths, the widgets' heights, empty widgets. All of it lives in learned.json next to the learned weights, so
"Reset layout" forgets it with the rest.

The layout mode (UN-084, Q-084-SWITCH): a desktop is on Columns or on the tiled Mosaic. The Mixed desktop starts on
Mosaic (the DEV: "my personal default for the mixed desktop i already have"), every other desktop on Columns; "Reset layout"
returns a desktop to its default. The mosaic's own sequence, the ratios the user dragged and the hover panels live under
__mosaic__ — learned layout of the desktop like the grid (static/mosaic.js turns them into pixels).

From use (CFG-1223): What's next's Day | Week | Tasks heights (__sections__); × under Ctrl closes a widget and leaves an
empty widget in its place; the picker in an empty widget puts any widget there (close_widget, fill_widget).

Website widgets (UN-094, CFG-1230: aos/websites.py, __web__) are widgets like any other here: placed, moved, sized, shaped;
the picker puts a new one in an empty widget's place, and × forgets it for good (the picker makes new ones). Drop areas
(CFG-1273: aos/baskets.py, __drop__) likewise — × forgets the widget, its basket stays. So do a lab's widgets (CFG-1313:
aos/labwall.py, __lab__ — the brain and the wiring).

Columns as containers (CFG-1373, UN-138; the DEV: "each column in our layout should have its children in a parent container"):
every column has a stable id the desktop keeps. On the Columns desk the base three (left, center, right) and the ones the
user spawns by dropping a widget or a tab between columns (c<n>, in __cols__; a column no widget sits in any more is gone
from the view); in the mosaic its columns (__mosaic__.cols: [{id: m<n>, rows: [[widget] or a side-by-side pair]}], the page
adopts the packer's clusters as columns once, so nothing moves). A chat tab dragged out of the chat is a pane (aos/panes.py,
__panes__), a widget like any other here (pane_add / pane_remove).

No ghost columns (the user 2026-12-10, verbatim: "removing last widget from a column doesnt replace it with an empty widget, so
the column stays as a ghost and can neither be used nor filled"): a spawned column whose last shown widget went holds an
empty widget (unghost, on every state read); removing that empty widget removes the column (remove_empty). "Chat
(Coordinator)" picked while the chat is on the desk is a second Coordinator ("creating a new coordinator just moves it"): the
Coordinator's tab as a pane in that place, the chat stays (fill_widget) — since CFG-1455 a chat widget of its own there (the
user 2026-12-11: "i need a mirror of the chat widget, so i can have two consoles ore chats of different projects side by side";
aos/chatwidgets.py, __chatw__): a widget like any other here."""
import re

from aos import baskets, chatwidgets, edges, labwall, panes, roles, websites
from aos.weights import STEP

COLS = ("left", "center", "right")
EXTRA_COL = re.compile(r"^c\d+$")    # a column the user spawned on the Columns desk
MOSAIC_COL = re.compile(r"^m\d+$")   # a column of the mosaic
MAX_COLS, MAX_MCOLS, MAX_ROWS, PAIR = 8, 24, 12, 2   # columns on the Columns desk (the base three included), in the mosaic; rows in one
NEW_PANE = "pane:new"   # the page's name for the pane it is placing, before the server gave it its id
FIXED = ("chat", "team")   # the chat's column is the centre by definition; the team's side is its strip inside the chat
MOVABLE = ("next", "projects", "people", "topics", "suggestions", "entertainment")   # server.AREA_BASE without FIXED
AREAS = FIXED + MOVABLE   # server.AREA_BASE's widgets
DESK = ("projects", "people", "next", "topics", "entertainment")   # on the desk beside the chat ("What goes together" left it, UN-072)
PICKABLE = DESK + ("chat",)   # what the picker in an empty widget offers (Q-073T-PICKER); the chat itself never closes
SECTIONS = {"next": ("today", "week", "tasks")}   # a widget's inner parts with height sliders under Ctrl (Q-NEXT-SLIDERS)
SECTION_RANGE = (0.01, 1.0)   # a section's share of its widget's sections
MAX_EMPTY = 8
WIDTH_RANGE = (0.05, 0.9)   # a column's share of the desk
HEIGHT_RANGE = (0.01, 50.0)  # a widget's share of its column; next to the stage it counts in the stage's units, so above 1
DEFAULT_DESKTOP = "default"
MODES = ("columns", "mosaic")
RATIO_RANGE = (0.45, 2.5)    # a widget's width : height in the mosaic (the DEV's spec: clamped, content covers)
EDGES = ("left", "right", "top", "bottom")
HOVER_KEYS = ("pos", "len", "w", "h")   # a hover panel: where on its edge, how long its handle, its last size — fractions of the desk
MOSAIC_EMPTY = {"order": [], "ratios": {}, "hover": {}}


def widgets(areas, learned):
    return set(areas) | set(learned.get("__empty__", [])) | set(websites.webs(learned)) | set(baskets.drops(learned)) \
        | set(panes.panes_of(learned)) | set(chatwidgets.of(learned)) \
        | set(labwall.labs(learned))   # the chat widgets beside the chat (CFG-1455), the lab widgets (CFG-1313)


def cols_of(learned):
    """The Columns desk's columns in their order (CFG-1373): the base three always, the spawned ones (c<n>) as kept — every
    entry valid, a hand edit never breaks the desk."""
    raw = learned.get("__cols__") if isinstance(learned, dict) else None
    out = []
    for c in raw if isinstance(raw, list) else []:
        if isinstance(c, str) and (c in COLS or EXTRA_COL.match(c)) and c not in out:
            out.append(c)
    out += [c for c in COLS if c not in out]
    extra = [c for c in out if c not in COLS][:MAX_COLS - len(COLS)]
    return [c for c in out if c in COLS or c in extra]


def _cols_ok(c):
    return (isinstance(c, list) and all(isinstance(x, str) and (x in COLS or EXTRA_COL.match(x)) for x in c)
            and len(set(c)) == len(c) and set(COLS) <= set(c) and len(c) <= MAX_COLS)


# ---- the mosaic's columns (CFG-1373): [{id, rows: [[widget] or a pair]}] ----
def _mcols_clean(v):
    """The mosaic's columns as stored, every part valid: what is damaged is left out (a hand edit never breaks the desk)."""
    out, ids, seen = [], set(), set()
    for c in v if isinstance(v, list) else []:
        cid = c.get("id") if isinstance(c, dict) else None
        if not isinstance(cid, str) or not MOSAIC_COL.match(cid) or cid in ids:
            continue
        rows = []
        for r in c.get("rows") if isinstance(c.get("rows"), list) else []:
            r = [k for k in (r if isinstance(r, list) else []) if isinstance(k, str) and k not in seen][:PAIR]
            seen.update(r)
            if r:
                rows.append(r)
        if rows:
            out.append({"id": cid, "rows": rows})
            ids.add(cid)
    return out


def _mcols_ok(v, items):
    """A posted set of mosaic columns: valid ids once each, every widget known and in one column only, a row one widget or
    a pair, the chat alone in its column."""
    if not isinstance(v, list) or len(v) > MAX_MCOLS:
        return False
    ids, seen = set(), set()
    for c in v:
        if not (isinstance(c, dict) and set(c) == {"id", "rows"} and isinstance(c["id"], str) and MOSAIC_COL.match(c["id"])
                and c["id"] not in ids):
            return False
        rows = c["rows"]
        if not (isinstance(rows, list) and 0 < len(rows) <= MAX_ROWS and all(isinstance(r, list) and 0 < len(r) <= PAIR for r in rows)):
            return False
        flat = [k for r in rows for k in r]
        if not all(isinstance(k, str) and k in items and k not in seen for k in flat) or len(set(flat)) != len(flat):
            return False
        if "chat" in flat and rows != [["chat"]]:
            return False
        ids.add(c["id"])
        seen.update(flat)
    return True


def _mcols_swap(cols, old, new):
    """The columns with `new` in `old`'s place and nowhere else (new None: old gone); emptied rows and columns go."""
    out = []
    for c in cols:
        rows = []
        for r in c["rows"]:
            r = [new if k == old else k for k in r if new is None or k != new]
            r = [k for k in r if k is not None]
            if r:
                rows.append(r)
        if rows:
            out.append({"id": c["id"], "rows": rows})
    return out


def _mosaic_without(m, wid):
    nm = {"order": [o for o in m["order"] if o != wid], "ratios": {k: v for k, v in m["ratios"].items() if k != wid},
          "hover": {k: v for k, v in m["hover"].items() if k != wid}}
    if "cols" in m:
        nm["cols"] = _mcols_swap(m["cols"], wid, None)
    return nm


def forget_places(learned, wid):
    """Every trace of a widget's place: its weight, column, height, order, hidden mark, mosaic cell, shape, hover panel."""
    out = {k: v for k, v in learned.items() if k != "area:" + wid}
    for key in ("__side__", "__heights__"):
        if isinstance(out.get(key), dict):
            out[key] = {k: v for k, v in out[key].items() if k != wid}
    if isinstance(out.get("__order__"), list):
        out["__order__"] = [o for o in out["__order__"] if o != wid]
    if isinstance(out.get("__hidden__"), list):
        out["__hidden__"] = [h for h in out["__hidden__"] if h != "area:" + wid]
    if isinstance(out.get("__mosaic__"), dict):
        out["__mosaic__"] = _mosaic_without(mosaic_of(out), wid)
    return out


def _num(v, lo, hi):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and lo <= v <= hi


def _keyed(d, ok_key, ok_val):
    return isinstance(d, dict) and all(isinstance(k, str) and ok_key(k) and ok_val(v) for k, v in d.items())


def _sections_ok(d):
    """{widget: {section: share}} with every section of that widget, each share in range."""
    return isinstance(d, dict) and all(
        k in SECTIONS and isinstance(v, dict) and set(v) == set(SECTIONS[k]) and all(_num(x, *SECTION_RANGE) for x in v.values())
        for k, v in d.items())


def _valid(body, known, learned):
    # the columns a side or a width may name: the posted ones, else the kept ones (CFG-1373)
    colset = set(body["cols"]) if _cols_ok(body.get("cols")) else set(cols_of(learned))
    checks = {
        "order": lambda o: isinstance(o, list) and all(isinstance(x, str) and x in known for x in o),
        "cols": _cols_ok,
        "sides": lambda d: _keyed(d, lambda k: k in known and k not in FIXED, lambda v: isinstance(v, str) and v in colset),
        "widths": lambda d: _keyed(d, lambda k: k in colset, lambda v: _num(v, *WIDTH_RANGE)),
        # the stage above the chat takes a dragged height too (the DEV: "drag control between youtube widget and chat ...")
        "heights": lambda d: _keyed(d, lambda k: (k in known or k == "stage") and k != "team", lambda v: _num(v, *HEIGHT_RANGE)),
        "sections": _sections_ok,
    }
    return all(check(body[part]) for part, check in checks.items() if part in body)


def place(learned, key, side):
    """A widget put into a column. Its dragged height was a share of the column it came from, so it stays behind."""
    out = dict(learned, __side__=dict(learned.get("__side__", {}), **{key: side}))
    if key in out.get("__heights__", {}):
        out["__heights__"] = {k: v for k, v in out["__heights__"].items() if k != key}
    return out


def apply(learned, body, areas):
    """(ok, learned with the posted parts merged in). Nothing changes unless every posted part is valid."""
    if not isinstance(body, dict) or not _valid(body, widgets(areas, learned), learned):
        return False, learned
    out = dict(learned)
    if "order" in body:
        out["__order__"] = list(body["order"])
    if "cols" in body:
        out["__cols__"] = list(body["cols"])
        if isinstance(out.get("__widths__"), dict):   # a column gone takes its width along (CFG-1373), its share stays
            out["__widths__"] = widths_kept(out["__widths__"], body["cols"])
    for key, side in body.get("sides", {}).items():
        out = place(out, key, side)
    for part, key in (("widths", "__widths__"), ("heights", "__heights__")):
        if part in body:
            out[key] = dict(out.get(key, {}), **{k: round(float(v), 4) for k, v in body[part].items()})
    if "sections" in body:   # per widget, all its sections at once (a drag posts the three shares)
        out["__sections__"] = dict(out.get("__sections__", {}),
                                   **{w: {k: round(float(v), 4) for k, v in s.items()} for w, s in body["sections"].items()})
    return True, out


def add_empty(learned):
    """(learned, id) with one more empty widget — free real estate — or (learned, None) at the cap."""
    have = list(learned.get("__empty__", []))
    if len(have) >= MAX_EMPTY:
        return learned, None
    n = 1
    while f"empty-{n}" in have:
        n += 1
    return dict(learned, __empty__=have + [f"empty-{n}"]), f"empty-{n}"


def remove_empty(learned, eid, areas=AREAS):
    """(ok, learned without that empty widget). The last widget of a column the user spawned takes the column along: removing
    it is how a column is removed (the user 2026-12-10, unghost would give the column a new one)."""
    have = learned.get("__empty__", [])
    if eid not in have:
        return False, learned
    col = (learned.get("__side__") or {}).get(eid)
    out = dict(learned, __empty__=[e for e in have if e != eid])
    for key in ("__side__", "__heights__"):
        if key in out:
            out[key] = {k: v for k, v in out[key].items() if k != eid}
    if "__order__" in out:
        out["__order__"] = [o for o in out["__order__"] if o != eid]
    if "__mosaic__" in out:
        out["__mosaic__"] = _mosaic_without(mosaic_of(out), eid)
    if isinstance(col, str) and EXTRA_COL.match(col) and col in cols_of(out) and not _shown_in(out, col, areas):
        out = _without_col(out, col)
    return True, out


# ---- no ghost columns (the user 2026-12-10: "removing last widget from a column doesnt replace it with an empty widget, so the
# column stays as a ghost and can neither be used nor filled") ----
def _shown_in(learned, col, areas):
    """The widgets shown in that column of the Columns desk: placed there, still there, not hidden, not folded onto an edge."""
    known, side = widgets(areas, learned), learned.get("__side__")
    hidden = set(learned.get("__hidden__") or []) if isinstance(learned.get("__hidden__"), list) else set()
    folded = set(edges.edges_of(learned).values())
    return [k for k, c in (side.items() if isinstance(side, dict) else ())
            if c == col and k in known and "area:" + k not in hidden and k not in folded]


def widths_kept(widths, cols):
    """The widths of the columns that stay, scaled so they hold the share of the desk all of them held (the user 2026-12-10: "i
    still have tons of unclaimable space right of my rightmost usable column" — a gone column's share went nowhere)."""
    num = {k: v for k, v in widths.items() if _num(v, 0.0, float("inf"))}
    kept = {k: v for k, v in num.items() if k in cols}
    total, rest = sum(num.values()), sum(kept.values())
    if len(kept) == len(num) or rest <= 0:
        return kept
    return {k: round(v * total / rest, 4) for k, v in kept.items()}


def _without_col(learned, col):
    out = dict(learned, __cols__=[c for c in cols_of(learned) if c != col])
    if isinstance(out.get("__widths__"), dict):
        out["__widths__"] = widths_kept(out["__widths__"], out["__cols__"])
    return out


def unghost(learned, areas, did=DEFAULT_DESKTOP):
    """On the Columns desk every column the user spawned shows a widget: one whose last widget went — removed, dragged away,
    hidden, folded onto an edge, or a file from before this — holds an empty widget at its bottom, whose picker fills it; at
    the empty widgets' cap the column goes instead. The state read applies it (server.settle_layout): one rule for every path.
    The base three hide while empty, as before; the mosaic draws no Columns column, so it is left alone."""
    if mode_of(learned, did) != "columns":
        return learned
    out = learned
    for c in cols_of(learned):
        if c in COLS or _shown_in(out, c, areas):
            continue
        nxt, eid = add_empty(out)
        if eid is None:
            out = _without_col(out, c)
            continue
        order = nxt.get("__order__") if isinstance(nxt.get("__order__"), list) else []
        side = nxt.get("__side__") if isinstance(nxt.get("__side__"), dict) else {}
        out = dict(nxt, __side__=dict(side, **{eid: c}), __order__=[o for o in order if o != eid] + [eid])
    return out


# ---- the layout mode and the mosaic (UN-084) ----
def default_mode(did):
    return "mosaic" if did == DEFAULT_DESKTOP else "columns"


def mode_of(learned, did):
    m = learned.get("__mode__")
    return m if m in MODES else default_mode(did)


def mosaic_of(learned):
    """The mosaic's parts with every part valid (a hand edit or an older file never breaks the desk)."""
    m = learned.get("__mosaic__")
    m = m if isinstance(m, dict) else {}
    order, ratios, hover = m.get("order"), m.get("ratios"), m.get("hover")
    out = {"order": [o for o in order if isinstance(o, str)] if isinstance(order, list) else [],
           "ratios": dict(ratios) if isinstance(ratios, dict) else {}, "hover": dict(hover) if isinstance(hover, dict) else {}}
    if "cols" in m:   # its columns (CFG-1373), once the page adopted them; a mosaic saved before reads as it did
        out["cols"] = _mcols_clean(m["cols"])
    return out


def _hover_ok(v):
    return isinstance(v, dict) and set(v) == {"edge", *HOVER_KEYS} and v["edge"] in EDGES and all(_num(v[k], 0.0, 1.0) for k in HOVER_KEYS)


def _valid_mosaic(body, known):
    items = known - {"team"}   # the team is a strip inside the chat
    checks = {
        "mode": lambda m: m in MODES,
        "order": lambda o: isinstance(o, list) and all(isinstance(x, str) and x in items for x in o) and len(set(o)) == len(o),
        "ratios": lambda d: _keyed(d, lambda k: k in items, lambda v: _num(v, *RATIO_RANGE)),
        "hover": lambda d: _keyed(d, lambda k: k in items and k != "chat", lambda v: v is None or _hover_ok(v)),   # the chat never leaves
        "cols": lambda c: _mcols_ok(c, items),   # its columns (CFG-1373)
    }
    return all(check(body[part]) for part, check in checks.items() if part in body)


def apply_mosaic(learned, body, areas):
    """(ok, learned with the posted mosaic parts merged in): the mode, the sequence, ratios (merged), hover panels (None
    takes one back), its columns (replaced as a whole). Nothing changes unless every posted part is valid."""
    if not isinstance(body, dict) or not _valid_mosaic(body, widgets(areas, learned)):
        return False, learned
    out, m = dict(learned), mosaic_of(learned)
    if "mode" in body:
        out["__mode__"] = body["mode"]
    if "order" in body:
        m["order"] = list(body["order"])
    if "ratios" in body:
        m["ratios"] = dict(m["ratios"], **{k: round(float(v), 4) for k, v in body["ratios"].items()})
    if "hover" in body:
        m["hover"] = {k: v for k, v in dict(m["hover"], **body["hover"]).items() if v is not None}
    if "cols" in body:
        m["cols"] = [{"id": c["id"], "rows": [list(r) for r in c["rows"]]} for c in body["cols"]]
    if any(part in body for part in ("order", "ratios", "hover", "cols")) or "__mosaic__" in out:
        out["__mosaic__"] = m
    return True, out


# ---- × under Ctrl and the picker in an empty widget (CFG-1223, Q-073T-CLOSE, Q-073T-PICKER) ----
def _seq_ok(seq, known, anchor):
    return (isinstance(seq, list) and all(isinstance(x, str) and x in known for x in seq)
            and len(set(seq)) == len(seq) and anchor in seq)


def _swap(seq, old, new):
    """seq with `new` in `old`'s place, and nowhere else."""
    return [new if k == old else k for k in seq if k != new]


def _placed_ok(body, learned, areas, did, anchor):
    """The arrangement the page posted fits the desktop's mode: the columns' order (no chat) and a column, or the
    mosaic's whole sequence and, optionally, a shape. Each mode keeps its own arrangement, as every move does."""
    known = widgets(areas, learned)
    if mode_of(learned, did) == "mosaic":
        return _seq_ok(body.get("order"), known - {"team"}, anchor) and ("ratio" not in body or _num(body["ratio"], *RATIO_RANGE))
    return _seq_ok(body.get("order"), known - set(FIXED), anchor) and body.get("side") in cols_of(learned)


def close_widget(learned, body, areas, did=DEFAULT_DESKTOP):
    """× under Ctrl: the widget leaves the desk (hidden, so "show <widget>" and the picker bring it back) and an empty
    widget with the picker takes its place — its slot in its column with its dragged height, or its place in the mosaic
    with its shape. (ok, learned, the empty widget's id — None at the cap, where the widget still goes)."""
    hidden = set(learned.get("__hidden__", [])) if isinstance(learned.get("__hidden__"), list) else set()
    key = body.get("key") if isinstance(body, dict) else None
    web = websites.is_web_id(key) and key in websites.webs(learned)   # a website widget (CFG-1230)
    drop = baskets.is_drop_id(key) and key in baskets.drops(learned)   # a Drop area (CFG-1273)
    chatw = chatwidgets.is_id(key) and key in chatwidgets.of(learned)   # a chat widget (CFG-1455)
    lab = labwall.is_lab_id(key) and key in labwall.labs(learned)   # a lab widget: the brain, the wiring (CFG-1313)
    if (not isinstance(body, dict) or (key not in DESK and not web and not drop and not chatw and not lab)
            or "area:" + key in hidden or not _placed_ok(body, learned, areas, did, key)):
        return False, learned, None
    # a website widget, a Drop area, a chat widget or a lab widget is gone for good (the picker makes new ones; a Drop area's
    # basket stays, CFG-1273); the others are hidden
    done = (lambda o: websites.forget(o, key)) if web else (lambda o: forget_places(baskets.without_drop(o, key), key)) \
        if drop else (lambda o: forget_places(chatwidgets.without(o, key), key)) if chatw \
        else (lambda o: forget_places(labwall.without(o, key), key)) if lab else (lambda o: o)   # noqa: E731
    out, eid = add_empty(learned if web or drop or chatw or lab
                         else dict(learned, __hidden__=sorted(hidden | {"area:" + key})))
    if eid is None:
        return True, done(out), None
    seq = _swap(body["order"], key, eid)
    if mode_of(out, did) == "mosaic":
        m = mosaic_of(out)
        ratio = body.get("ratio", m["ratios"].get(key))
        shape = {eid: round(float(ratio), 4)} if ratio is not None else {}
        cols = {"cols": _mcols_swap(m["cols"], key, eid)} if "cols" in m else {}   # the empty widget in its column's place (CFG-1373)
        return True, done(dict(out, __mosaic__=dict(m, order=seq, ratios=dict(m["ratios"], **shape), **cols))), eid
    h = out.get("__heights__", {})
    out = dict(out, __order__=seq, __side__=dict(out.get("__side__", {}), **{eid: body["side"]}))
    if key in h:
        out["__heights__"] = dict(h, **{eid: h[key]})
    return True, done(out), eid


def _fill_mosaic(out, eid, key, order):
    m = mosaic_of(out)
    ratios = dict(m["ratios"], **({key: m["ratios"][eid]} if eid in m["ratios"] else {}))   # the place's shape, if it had one
    hover = {k: v for k, v in m["hover"].items() if k != key}   # a hover panel comes out of its edge into the place
    cols = {"cols": _mcols_swap(m["cols"], eid, key)} if "cols" in m else {}   # into the empty widget's column, out of its own (CFG-1373)
    return dict(out, __mosaic__=dict(m, order=_swap(order, eid, key), ratios=ratios, hover=hover, **cols))


def _fill_column(out, eid, key, side, order):
    h = out.get("__heights__", {})
    out = dict(place(out, key, side), __order__=_swap(order, eid, key))   # its old height stays behind (place)
    if eid in h:
        out["__heights__"] = dict(out.get("__heights__", {}), **{key: h[eid]})   # the place's height comes along
    return out


def _chat_to(out, side):
    """The chat's column is the centre by definition: picked into a side column, the chat brings its whole column there."""
    cols = cols_of(out)
    i, j = cols.index("center"), cols.index(side)
    cols[i], cols[j] = cols[j], cols[i]
    return dict(out, __cols__=cols)


def fill_widget(learned, body, areas, did=DEFAULT_DESKTOP, coordinator=None):
    """The picker in an empty widget: the picked widget takes the empty widget's place — a hidden one is shown there, one
    on the desk, a hover panel or an edge panel (CFG-1346) moves there (duplicates come with unified tabs, CFG-1204) — and
    the empty widget is gone. The chat while it is on the desk is the exception: a NEW chat widget there, with its own tabs
    (CFG-1455, aos/chatwidgets.py; it replaced CFG-1433's second Coordinator pane), and the chat stays where it is. `coordinator`
    is no longer used here (kept for the callers). (ok, learned)"""
    key = body.get("key") if isinstance(body, dict) else None
    known = key in PICKABLE or (websites.is_web_id(key) and key in websites.webs(learned)) \
        or (baskets.is_drop_id(key) and key in baskets.drops(learned)) \
        or (panes.is_pane_id(key) and key in panes.panes_of(learned)) \
        or (chatwidgets.is_id(key) and key in chatwidgets.of(learned)) \
        or (labwall.is_lab_id(key) and key in labwall.labs(learned))   # a new website widget (CFG-1230), Drop area (CFG-1273) or lab widget (CFG-1313); a pane or chat widget dropped onto it
    if (not isinstance(body, dict) or not isinstance(body.get("id"), str) or body["id"] not in learned.get("__empty__", [])
            or not known or not _placed_ok(body, learned, areas, did, body["id"])):
        return False, learned
    eid, key, start = body["id"], body["key"], learned
    # "Chat" while the chat is on the desk: a chat widget of its own there (CFG-1455, the user 2026-12-11: "i need a mirror of the
    # chat widget, so i can have two consoles ore chats of different projects side by side") — a new one each time
    if key == "chat" and "area:chat" not in (learned.get("__hidden__") or []):
        learned, key = chatwidgets.add(learned)
        if key is None:   # at the chat widgets' cap
            return False, start
    out = edges.without(dict(learned, __hidden__=[h for h in learned.get("__hidden__", []) if h != "area:" + key]), key)
    if mode_of(out, did) == "mosaic":
        out = _fill_mosaic(out, eid, key, body["order"])
    elif key == "chat":
        out = _chat_to(out, body["side"])
    else:
        out = _fill_column(out, eid, key, body["side"], body["order"])
    return remove_empty(out, eid, areas)


def scale_height(learned, area, op):
    """+ and − keep working on a widget whose height the user dragged: they step that height."""
    h = learned.get("__heights__", {})
    if area not in h or op not in ("grow", "shrink"):
        return learned
    f = h[area] * (STEP if op == "grow" else 1 / STEP)
    return dict(learned, __heights__=dict(h, **{area: round(min(HEIGHT_RANGE[1], max(HEIGHT_RANGE[0], f)), 4)}))


def view(learned, did=DEFAULT_DESKTOP):
    # a spawned column no widget sits in any more is gone, with its width (CFG-1373); the base three always stay
    used = {v for v in (learned.get("__side__") or {}).values() if isinstance(v, str)}
    cols = [c for c in cols_of(learned) if c in COLS or c in used]
    widths = learned.get("__widths__", {})
    return {"order": learned.get("__order__", []), "cols": cols,
            "widths": {k: v for k, v in widths.items() if k in cols} if isinstance(widths, dict) else {},
            "heights": learned.get("__heights__", {}),
            "empty": learned.get("__empty__", []), "sections": learned.get("__sections__", {}),
            "mode": mode_of(learned, did), "default_mode": default_mode(did), "mosaic": mosaic_of(learned)}


# ---- a chat tab as a pane (CFG-1373, aos/panes.py) ----
def _subst(v, old, new):
    """v with the string `old` — a value, a list item or a key — replaced by `new` throughout."""
    if isinstance(v, str):
        return new if v == old else v
    if isinstance(v, list):
        return [_subst(x, old, new) for x in v]
    if isinstance(v, dict):
        return {(new if k == old else k): _subst(x, old, new) for k, x in v.items()}
    return v


def chat_out(learned, tab, coordinator=None):
    """CFG-1494 (the owner 2026-12-13: the second chat had no title line and no way to add tabs — further chats or websites — and a
    chat dragged into it split the widget in two): a session's or a persona chat's tab dragged out of a chat is a
    CHAT WIDGET of its own holding that tab (aos/chatwidgets.py) — the same widget "Chat" in the picker makes, with its title line,
    its tab row and its "+" — never a bare pane. (learned, chat widget id); (learned, None) for a tab that cannot be one (not a
    tab, the browser's, a document's) or at the chat widgets' cap. CFG-1673 (the user 2026-12-22: "make the home tab draggable so
    ican move ot over to chat 2 widget"): the Coordinator's Home tab moves like any other — `coordinator` is kept for the callers."""
    if not chatwidgets.tab_ok(tab):
        return learned, None
    out, cid = chatwidgets.add(learned)
    if cid is None:
        return learned, None
    return chatwidgets.set_tabs(out, cid, [tab], tab), cid


TABS_REPAIRED = "__chatw_tabs_repaired__"   # the one-time repair of the desktop's tab list (held_tabs) was done


def held_tabs(learned):
    """Every tab a chat widget of this desktop holds (CFG-1494): the desktop's own tab list must not name one of them — a tab is
    either the chat's or a widget's — except the deliberate second window (CFG-1455's "open it in a second window?" → Yes),
    which the page writes into the list on purpose and the server repairs only once (server.settle_layout, TABS_REPAIRED)."""
    return {t for rec in chatwidgets.of(learned).values() for t in rec["tabs"]}


def adopt_panes(learned, coordinator=None):
    """CFG-1494: every session or persona-chat pane a desktop still has from before (CFG-1373's `pane-<n>`) becomes a chat widget
    holding its tab, in the very same place — column, slot, height, order, mosaic cell, shape, hover panel, edge panel; the browser's
    panes (CFG-1449) stay panes. The state read applies it (server.settle_layout), so the desk he has today is right at the next
    page load. A pane that cannot become one (the chat widgets' cap) stays as it is. `coordinator` is accepted for the callers'
    symmetry and not used: a Coordinator pane he made is adopted too (a chat widget may hold Home, CFG-1455)."""
    out = learned
    for pid, rec in panes.panes_of(learned).items():
        if rec["tab"] in panes.MULTI:
            continue
        rest, _tab = panes.without(out, pid)
        nxt, cid = chat_out(rest, rec["tab"])
        if cid is None:
            continue
        out = dict(_subst({k: v for k, v in nxt.items() if k != chatwidgets.KEY}, pid, cid), **{chatwidgets.KEY: nxt[chatwidgets.KEY]})
    return out


def browser_to_chat(learned, pid):
    """CFG-1715 (UN-140, the owner 2026-12-23: "the plus in the browser widget must offer the same items as the plus in the chat
    widgets, meaning probably a full merge/unification of the chat and web widgets"): a browser widget (a pane of the docked
    browser's tab) whose "+" opens anything but a website becomes a chat widget in its very place — column, slot, height, order,
    mosaic cell, shape, hover panel, edge panel — showing its websites (`active` the browser's tab), with no hand tab yet; its
    websites' homes are the dock's to rename (aos/dock.py rehome_place). (learned, chat widget id); (learned, None) for no browser
    widget of that id or at the chat widgets' cap. Only this step changes a stored browser widget: a desktop's others stay panes."""
    rec = panes.panes_of(learned).get(pid) if panes.is_pane_id(pid) else None
    if not rec or rec["tab"] not in panes.MULTI:
        return learned, None
    rest, _tab = panes.without(learned, pid)
    nxt, cid = chatwidgets.add(rest)
    if cid is None:
        return learned, None
    nxt = chatwidgets.set_tabs(nxt, cid, [], chatwidgets.BROWSER)
    out = dict(_subst({k: v for k, v in nxt.items() if k != chatwidgets.KEY}, pid, cid), **{chatwidgets.KEY: nxt[chatwidgets.KEY]})
    # CFG-1715 S2: the presentation widget stays it — his flag follows the id (above); the guessed one (the first browser widget) is flagged
    return (dict(out, **{roles.KEY: cid}) if roles.presentation(learned) == pid else out), cid


def pane_add(learned, body, areas, coordinator=None, did=DEFAULT_DESKTOP):
    """(ok, learned, widget id, why not): the tab dragged out — since CFG-1494 a chat widget holding it (chat_out); the docked
    browser's tab a pane, a new one each time (CFG-1449) — placed where the page dropped it, all at once: "layout" (the Columns
    desk's parts, as POST /api/layout), "mosaic" (as POST /api/mosaic), "edge" (onto that edge panel), each naming the new widget
    "pane:new"; "fill" (let go on an empty widget: {id, order, side} as the picker posts them) puts it in that widget's place (the
    user 2026-12-10: "it went into an additional new row"). One part that does not fit refuses the whole of it."""
    if not isinstance(body, dict):
        return False, learned, None, "nothing to add"
    tab = body.get("tab")
    if tab in panes.MULTI:
        out, pid = panes.add(learned, tab, coordinator)
        why = "that tab cannot be a pane"
    else:
        out, pid = chat_out(learned, tab, coordinator)
        why = "that tab cannot go there" if not chatwidgets.tab_ok(tab) or (coordinator and tab == coordinator) \
            else f"that is enough chat widgets ({chatwidgets.MAX})"
    if pid is None:
        return False, learned, None, why
    if isinstance(body.get("fill"), dict):
        ok, out = fill_widget(out, dict(body["fill"], key=pid), areas, did)
        if not ok:
            return False, learned, None, "that empty widget is not there"
    if "layout" in body:
        ok, out = apply(out, _subst(body["layout"], NEW_PANE, pid), areas)
        if not ok:
            return False, learned, None, "that place does not fit the desk"
    if "mosaic" in body:
        ok, out = apply_mosaic(out, _subst(body["mosaic"], NEW_PANE, pid), areas)
        if not ok:
            return False, learned, None, "that place does not fit the mosaic"
    if body.get("edge") is not None:
        ok, out, why = edges.put(out, pid, body["edge"], widgets(areas, out))
        if not ok:
            return False, learned, None, why
    return True, out, pid, None


def pane_remove(learned, pid):
    """(ok, learned, tab): the pane leaves the desk — every place it had, its edge panel — and its tab goes back to the tab row."""
    out, tab = panes.without(learned, pid)
    if tab is None:
        return False, learned, None
    return True, edges.without(forget_places(out, pid), pid), tab
