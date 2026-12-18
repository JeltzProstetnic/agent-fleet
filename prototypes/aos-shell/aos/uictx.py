"""The view line (CFG-1441) — what the user is looking at, carried with a line he writes in an AFOS chat. The user 2026-12-10,
after the Coordinator read "this tab" as a pane: "\"this tab\" is the tab right of yours" / "obviousle that piece of context
wasnt sent along". The page (static/app.js uiView) sends its view with every session and Coordinator line — where he typed,
the chat's active tab, the tabs that are panes on the desk, the widget he touched last — and the server adds the desktop from
its own state. One short machine line at the very end of what the session gets, after the attachments and the docked page's
line:

    <his words> [attached: …] [AFOS: he is looking at …] [AFOS view: desktop Work · typed in the chat · chat tab alpha · panes waity · last widget Projects]

Every value is one clean piece: no bracket (the line ends at its own "]", which is how the page finds it and never draws it,
static/attach.js splitLine), no "·" (the separator), no comma in a pane's name (the list's), no line break or control character;
each cut to VALUE_MAX, at most PANES_MAX panes, the whole line at most LINE_MAX. No view from the page — a tool posting to the
API, an older page — no line."""
import re

PREFIX = "[AFOS view: "
# one value: a tab's or a widget's name, the desktop's — CFG-1441 B3 (the user: "Name them"): long enough for a site's host and
# title, a document's name, a sender
VALUE_MAX = 80
PANES_MAX = 8      # the panes named
LINE_MAX = 480     # the whole line, brackets included
_CTRL = re.compile(r"[\x00-\x1f\x7f]")


def clean(v, comma=False):
    """One value as the line carries it, or "" for anything that is not a non-empty string."""
    if not isinstance(v, str):
        return ""
    s = _CTRL.sub(" ", v).replace("·", " ").replace("[", "").replace("]", "")
    if comma:
        s = s.replace(",", " ")
    s = " ".join(s.split())
    return s if len(s) <= VALUE_MAX else s[:VALUE_MAX - 1].rstrip() + "…"


def line(ui, desktop=None):
    """The view line for the page's view `ui` ({typed, chat, panes, widget}) on `desktop`, or None without a view."""
    if not isinstance(ui, dict):
        return None
    typed = clean(ui.get("typed"))
    # CFG-1584 (the user 2026-12-18: "the browser tab context should not go into sessions, ONLY if the typing happens IN the browser
    # tab"): a browser pane or last widget is named only when the line was typed in that very browser pane
    def shown(name, comma=False):
        n = clean(name, comma=comma)
        is_browser = n == "browser" or n.startswith("browser ")
        return n if n and (not is_browser or typed == f"pane {clean(name)}") else ""
    panes = ui.get("panes") if isinstance(ui.get("panes"), list) else []
    panes = [p for p in (shown(x, comma=True) for x in panes) if p][:PANES_MAX]
    parts = [("typed in", typed), ("chat tab", clean(ui.get("chat")))]
    parts += [("panes", ", ".join(panes)), ("last widget", shown(ui.get("widget")))]
    parts = [f"{label} {v}" for label, v in parts if v]
    if not parts:
        return None
    d = clean(desktop)
    s = PREFIX + " · ".join(([f"desktop {d}"] if d else []) + parts) + "]"
    return s if len(s) <= LINE_MAX else s[:LINE_MAX - 2].rstrip() + "…]"


def attach(text, ui, desktop=None):
    """`text` with the view line at its end — only when there is a line to send at all (no words, no files: nothing)."""
    v = line(ui, desktop) if text else None
    return f"{text} {v}" if v else text
