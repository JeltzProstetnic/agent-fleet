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
    """(ok, learned): the column on that edge is on the desk again."""
    have = cols_of(learned)
    if edge not in have:
        return False, learned
    return True, dict(learned, **{COLS_KEY: {e: c for e, c in have.items() if e != edge}})


def cols_view(learned, cols):
    """What the page draws: {edge: column} for the folded columns this desk has."""
    return {e: c for e, c in cols_of(learned).items() if c in cols}
