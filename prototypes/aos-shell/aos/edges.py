"""Auto-collapse panels (UN-133, CFG-1346). The DEV 2026-12-08 on the two variants: "build only the easier one for now: a whole
length of window border edge strip for a single hover panel" — a widget folded onto an edge of the desk: a thin strip
along that whole edge, its panel opening on hover (static/edges.js, static/edges-ui.js). One panel per edge.

    learned.json  __edges__  {edge: widget}

The desktop's learned layout like the grid and the mosaic, so it survives a reload, a copied desktop brings it along and
"Reset layout" forgets it with the rest. A widget on an edge keeps its place on the desk (column, order, mosaic cell) for
when it goes back. The chat never leaves the desk, the team is a strip inside it, an empty widget holds nothing to fold
away. A hidden widget, or one forgotten for good (a closed website widget), holds its edge for nobody: it is not shown,
and another widget may take the edge. No imports from layout: layout's picker uses without() here."""
import re

EDGES = ("left", "right", "top", "bottom")
KEY = "__edges__"
NEVER = ("chat", "team")
_EMPTY = re.compile(r"^empty-\d+$")


def edges_of(learned):
    """{edge: widget}, every entry valid (a hand edit never breaks the desk): a known edge, a widget id, one edge per widget."""
    raw = learned.get(KEY) if isinstance(learned, dict) else None
    out, seen = {}, set()
    if isinstance(raw, dict):
        for e in EDGES:
            w = raw.get(e)
            if isinstance(w, str) and w and w not in NEVER and w not in seen:
                out[e] = w
                seen.add(w)
    return out


def edge_of(learned, widget):
    return next((e for e, w in edges_of(learned).items() if w == widget), None)


def _shown(learned, widget, known):
    return widget in known and "area:" + widget not in set(learned.get("__hidden__", []) or [])


def put(learned, widget, edge, known):
    """(ok, learned, why not): the widget folds onto that edge — off the desk, its place there kept; a mosaic hover panel
    leaves its handle. A taken edge refuses and says by whom; a widget on another edge moves and frees that one."""
    if edge not in EDGES:
        return False, learned, "no such edge"
    if not isinstance(widget, str) or widget in NEVER or _EMPTY.match(widget) or widget not in known:
        return False, learned, "that widget cannot fold onto an edge"
    cur = edges_of(learned)
    other = cur.get(edge)
    if other not in (None, widget) and _shown(learned, other, known):
        return False, learned, f"the {edge} edge holds {other} already"
    if edge in cols_of(learned):
        return False, learned, f"the {edge} edge holds a folded column already"
    out = dict(learned, **{KEY: dict({e: w for e, w in cur.items() if w != widget and e != edge}, **{edge: widget})})
    m = out.get("__mosaic__")
    if isinstance(m, dict) and isinstance(m.get("hover"), dict) and widget in m["hover"]:
        out["__mosaic__"] = dict(m, hover={k: v for k, v in m["hover"].items() if k != widget})
    return True, out, None


def without(learned, widget):
    """The learned layout with that widget on no edge (its desk place untouched)."""
    if KEY not in learned:
        return learned
    return dict(learned, **{KEY: {e: w for e, w in edges_of(learned).items() if w != widget}})


def back(learned, widget):
    """(ok, learned): the widget leaves its edge and is on the desk again, in the place it had."""
    if widget not in edges_of(learned).values():
        return False, learned
    return True, without(learned, widget)


def view(learned, known):
    """What the page draws: {edge: widget} for the widgets of this desktop that are shown."""
    return {e: w for e, w in edges_of(learned).items() if _shown(learned, w, known)}


# ---- CFG-1580: a whole side column folded onto its edge (the owner 2026-12-18: "when a side adjacent row is resized below its
# minimum size it should become a mouse-over hover panel"; Q-1580-RESTORE: "Drag the strip inward"). learned.json
# __edgecols__ {edge: column}: the column stays in __cols__ with its widgets, sides, order and heights — the page draws it as the
# edge's panel instead of on the desk; unfolding brings it back at the widths the page posts. The chat's column never folds. ----
COLS_KEY = "__edgecols__"
SIDES = ("left", "right")
CHAT_COL = "center"


def cols_of(learned):
    """{edge: column}, every entry valid: a side edge, a column id, one edge per column, an edge no widget's panel holds."""
    raw = learned.get(COLS_KEY) if isinstance(learned, dict) else None
    taken, out, seen = edges_of(learned), {}, set()
    if isinstance(raw, dict):
        for e in SIDES:
            c = raw.get(e)
            if isinstance(c, str) and c and c != CHAT_COL and c not in seen and e not in taken:
                out[e] = c
                seen.add(c)
    return out


def fold(learned, col, edge, cols):
    """(ok, learned, why not): the column folds onto that side edge. A taken edge, the chat's column, a column not on this desk
    or one folded already refuse and change nothing."""
    if edge not in SIDES:
        return False, learned, "a column folds only onto the left or the right edge"
    if not isinstance(col, str) or col == CHAT_COL or col not in cols:
        return False, learned, "that column cannot fold onto an edge"
    have = cols_of(learned)
    if col in have.values():
        return False, learned, "that column is folded already"
    if edge in edges_of(learned) or edge in have:
        return False, learned, f"the {edge} edge holds a panel already"
    return True, dict(learned, **{COLS_KEY: dict(have, **{edge: col})}), None


def unfold(learned, edge):
    """(ok, learned): the column on that edge is on the desk again; its side buttons' pins go (CFG-1716), the ratios stay."""
    have = cols_of(learned)
    if edge not in have:
        return False, learned
    out = dict(learned, **{COLS_KEY: {e: c for e, c in have.items() if e != edge}})
    if PINS_KEY in out:
        out[PINS_KEY] = {e: k for e, k in pins_of(learned).items() if e != edge}
    return True, out


def cols_view(learned, cols):
    """What the page draws: {edge: column} for the folded columns this desk has."""
    return {e: c for e, c in cols_of(learned).items() if c in cols}


# ---- CFG-1716 (UN-140, the owner 2026-12-23: "the current leftmost columns widgets become separate side buttons that each
# collapse/uncollapse their respective side panel. when more than one is pinned, they share vertical space by 50:50 by default
# or the last persisted value for the pairing"). A folded column's strip is a rail of side buttons, one per widget (the page
# draws it, static/edges-ui.js). learned.json __sidepins__ {edge: [widget]}: the panels pinned open, so a reload and another
# browser show them again; __sideratios__ {"a|b": [share]}: the heights of each SET of pinned widgets (its keys sorted and
# joined, the shares in that order), kept when the set changes so the same set comes back at its ratio. ----
PINS_KEY = "__sidepins__"
RATIOS_KEY = "__sideratios__"
MAX_RATIOS = 64


def _keys_ok(keys):
    return isinstance(keys, list) and all(isinstance(k, str) and k and k not in NEVER for k in keys)


def pins_of(learned):
    """{edge: [widget]} for the edges holding a folded column, duplicates and junk dropped."""
    raw = learned.get(PINS_KEY) if isinstance(learned, dict) else None
    folded, out = cols_of(learned), {}
    if isinstance(raw, dict):
        for e, keys in raw.items():
            if e in folded and isinstance(keys, list):
                ks = list(dict.fromkeys(k for k in keys if isinstance(k, str) and k and k not in NEVER))
                if ks:
                    out[e] = ks
    return out


def set_pins(learned, edge, keys, known):
    """(ok, learned, why not): the panels pinned open on that edge's side buttons, in the order the page draws them."""
    if edge not in cols_of(learned):
        return False, learned, "no column is folded onto that edge"
    if not _keys_ok(keys) or any(k not in known for k in keys):
        return False, learned, "those widgets cannot be pinned there"
    pins = dict(pins_of(learned), **{edge: list(dict.fromkeys(keys))})
    return True, dict(learned, **{PINS_KEY: {e: k for e, k in pins.items() if k}}), None


def _shares_ok(v, n):
    return isinstance(v, list) and len(v) == n and all(isinstance(x, (int, float)) and not isinstance(x, bool) and x > 0 for x in v)


def ratios_of(learned):
    """{set key: [share]}: every entry a set of two or more widgets with one positive share each."""
    raw = learned.get(RATIOS_KEY) if isinstance(learned, dict) else None
    out = {}
    if isinstance(raw, dict):
        for k, v in raw.items():
            parts = k.split("|") if isinstance(k, str) else []
            if len(parts) >= 2 and len(set(parts)) == len(parts) and parts == sorted(parts) and _shares_ok(v, len(parts)):
                out[k] = list(v)
    return out


def set_ratio(learned, keys, shares, known):
    """(ok, learned, why not): the heights of that set of pinned widgets, shares in the drawn order → kept in sorted order."""
    if not _keys_ok(keys) or len(keys) < 2 or len(set(keys)) != len(keys) or any(k not in known for k in keys):
        return False, learned, "a ratio needs two or more widgets"
    if not _shares_ok(shares, len(keys)):
        return False, learned, "one positive share per widget"
    total, order = float(sum(shares)), sorted(keys)
    have = ratios_of(learned)
    key = "|".join(order)
    have.pop(key, None)
    have[key] = [round(shares[keys.index(k)] / total, 4) for k in order]
    return True, dict(learned, **{RATIOS_KEY: dict(list(have.items())[-MAX_RATIOS:])}), None


def sides_view(learned):
    """What the page draws on the side buttons: {"pins": {edge: [widget]}, "ratios": {set key: [share]}}."""
    return {"pins": pins_of(learned), "ratios": ratios_of(learned)}
