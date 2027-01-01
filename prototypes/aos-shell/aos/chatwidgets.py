"""Chat widgets beside the chat (CFG-1455, UN-045). The user 2026-12-11, verbatim: "the coordinator widget is also a bit of a
misunderstanding. strictly i dont need a mirror of the coordinator, i need a mirror of the chat widget, so i can have two consoles
ore chats of different projects side by side". "Chat" picked in an empty widget is a chat widget of its own: its own tab row —
any project's chat or console, a persona's chat, and its own websites (the docked browser's place, aos/dock.py) — placed, moved,
sized and put onto an edge like any other widget, and kept with the desktop:

    learned.json  __chatw__  {"chatw-<n>": {"tabs": ["<session or persona chat tab>", …], "active": "<tab>" | "web:dock" | null,
                                            "view": "chat" | "console"}}

`view` (the user, Q-1455-B1: "Switch per widget"): the widget's own chat | console switch, kept with its tabs; absent until the
page first draws the widget, which gives it the main chat's view then (static/chatw-ui.js).

A tab may be open in the chat and in a chat widget at once only after the page asked him (the exception, "are you sure you want
to open \"project xy\" in a second window? it is already open in \"position\", tab nr. x."); the server keeps what it is sent. The
browser is no hand tab here (its websites are buttons of their own, as in the chat): `active` names it while one of the widget's
websites shows. No imports from layout: layout counts chat widgets as widgets and forgets their places."""
import re

KEY = "__chatw__"
MAX = 4
TABS_MAX = 24
TAB_MAX = 80   # as a desktop's tab (aos/desktops.py TAB_MAX)
BROWSER = "web:dock"   # the docked browser's tab (aos/dock.py TAB): never a hand tab, the active one while a website shows
VIEWS = ("chat", "console")
_ID = re.compile(r"^chatw-\d{1,4}$")
_DOC = re.compile(r"^office:[0-9A-Za-z_-]{1,40}$")   # a document's tab — the dock's office:lo-N (aos/office.py, CFG-1469) or the embedded office's office:<id> (aos/wopi.py, CFG-1507 C3): like the browser, active but never a hand tab
_PAD = re.compile(r"^pad:[0-9A-Za-z_-]{1,40}$")   # a scratchpad's tab (aos/scratchpad.py, CFG-1214): the same way


def is_id(k):
    return isinstance(k, str) and bool(_ID.match(k))


def is_doc(k):
    return isinstance(k, str) and bool(_DOC.match(k))


def is_pad(k):
    return isinstance(k, str) and bool(_PAD.match(k))


def _tab_ok(t):
    return isinstance(t, str) and 0 < len(t) <= TAB_MAX and t == t.strip() and t != BROWSER and not t.startswith(("web:", "office:", "pad:"))


def tab_ok(t):
    """Whether `t` can be a chat widget's tab: a session's or a persona chat's, never the browser's or a document's."""
    return _tab_ok(t)


def _clean(rec):
    raw = rec.get("tabs") if isinstance(rec, dict) else None
    tabs = []
    for t in raw if isinstance(raw, list) else []:
        if _tab_ok(t) and t not in tabs and len(tabs) < TABS_MAX:
            tabs.append(t)
    act = rec.get("active") if isinstance(rec, dict) else None
    active = act if act in tabs or act == BROWSER or is_doc(act) or is_pad(act) else (tabs[0] if tabs else None)
    view = rec.get("view") if isinstance(rec, dict) else None
    return {"tabs": tabs, "active": active, **({"view": view} if view in VIEWS else {})}


def of(learned):
    """{chat widget id: {tabs, active}}, every entry valid (a hand edit never breaks the desk), at most MAX."""
    raw = learned.get(KEY) if isinstance(learned, dict) else None
    out = {}
    for cid, rec in (raw.items() if isinstance(raw, dict) else ()):
        if is_id(cid) and len(out) < MAX:
            out[cid] = _clean(rec)
    return out


def add(learned):
    """(learned with a new, empty chat widget, its id) — (learned, None) at the cap."""
    have = of(learned)
    if len(have) >= MAX:
        return learned, None
    n = 1
    while f"chatw-{n}" in have:
        n += 1
    cid = f"chatw-{n}"
    return dict(learned, **{KEY: dict(have, **{cid: {"tabs": [], "active": None}})}), cid


def set_tabs(learned, cid, tabs, active):
    """The widget's tabs as the page has them now, cleaned; an unknown widget changes nothing."""
    have = of(learned)
    if cid not in have:
        return learned
    return dict(learned, **{KEY: dict(have, **{cid: _clean({"tabs": tabs, "active": active, "view": have[cid].get("view")})})})


def set_view(learned, cid, view):
    """The widget's own chat | console switch (Q-1455-B1); an unknown widget or a view that is neither changes nothing."""
    have = of(learned)
    if cid not in have or view not in VIEWS:
        return learned
    return dict(learned, **{KEY: dict(have, **{cid: dict(have[cid], view=view)})})


def without(learned, cid):
    """learned without that chat widget's record (its places are layout's to forget)."""
    have = of(learned)
    if cid not in have:
        return learned
    return dict(learned, **{KEY: {k: v for k, v in have.items() if k != cid}})
