"""Tabs as panes (CFG-1373, UN-138). The DEV 2026-12-08, verbatim: "tabs should be draggable onto a column or into a column, so
users can have: two chats or webpages side by side, or their webpage with chat next to their session with chat." A chat tab —
a session, one of a persona's chats, the docked browser — dragged out of the chat's tab row is a pane: its own widget with
its own chat input, placed, moved, sized and put onto an edge like any other; its × (or dragging it back onto the tab row)
returns it to the tab row. The Coordinator's tab stays the chat's own.

    learned.json  __panes__  {"pane-<n>": {"tab": "<the chat tab>"}}

The desktop's learned layout like the grid and the mosaic: a copied desktop brings its panes along, "Reset layout" forgets
them (the page puts their tabs back into the tab row). One pane per tab — except the docked browser's: CFG-1449 (the user:
"having two or more websites open side by side is something every user will expect to work"; "taking into account the
possibility of multiple browser widgets") — every website button dragged out onto the desk is a browser widget of its own,
so that tab may be several panes at once (MULTI), each a new one. No imports from layout: layout counts panes as widgets and
forgets a pane's places (pane_add / pane_remove there)."""
import re

KEY = "__panes__"
MAX_PANES = 8
TAB_MAX = 80   # as a desktop's tab (aos/desktops.py TAB_MAX)
MULTI = ("web:dock",)   # the docked browser's tab (aos/dock.py TAB): a browser widget each time (CFG-1449)
_ID = re.compile(r"^pane-\d+$")


def is_pane_id(k):
    return isinstance(k, str) and bool(_ID.match(k))


def _tab_ok(tab):
    return isinstance(tab, str) and 0 < len(tab) <= TAB_MAX and tab == tab.strip()


def panes_of(learned):
    """{pane id: {"tab"}}, every entry valid (a hand edit never breaks the desk): a pane id, a tab, one pane per tab (MULTI's
    tab: as many as there are)."""
    raw = learned.get(KEY) if isinstance(learned, dict) else None
    out, seen = {}, set()
    if isinstance(raw, dict):
        for pid, rec in raw.items():
            tab = rec.get("tab") if isinstance(rec, dict) else None
            if is_pane_id(pid) and _tab_ok(tab) and (tab not in seen or tab in MULTI) and len(out) < MAX_PANES:
                out[pid] = {"tab": tab}
                seen.add(tab)
    return out


def pane_of(learned, tab):
    return next((pid for pid, rec in panes_of(learned).items() if rec["tab"] == tab), None)


def panes_with(learned, tab):
    """Every pane of that tab, in order — the browser widgets of a desktop (CFG-1449)."""
    return [pid for pid, rec in panes_of(learned).items() if rec["tab"] == tab]


def add(learned, tab, coordinator=None):
    """(learned, pane id): the tab as a pane — the pane it already has, or a new one (MULTI's tab: always a new one);
    (learned, None) for a tab that cannot be one (not a tab, the Coordinator's) or at the cap."""
    if not _tab_ok(tab) or (coordinator and tab == coordinator):
        return learned, None
    have = panes_of(learned)
    old = next((pid for pid, rec in have.items() if rec["tab"] == tab), None)
    if old and tab not in MULTI:
        return learned, old
    if len(have) >= MAX_PANES:
        return learned, None
    n = 1
    while f"pane-{n}" in have:
        n += 1
    pid = f"pane-{n}"
    return dict(learned, **{KEY: dict(have, **{pid: {"tab": tab}})}), pid


def without(learned, pid):
    """(learned without that pane's record, its tab) — (learned, None) for no such pane. Its places are layout's to forget."""
    have = panes_of(learned)
    if pid not in have:
        return learned, None
    return dict(learned, **{KEY: {k: v for k, v in have.items() if k != pid}}), have[pid]["tab"]
