"""Widget roles (CFG-1715 S2, CFG-1741). The owner 2026-12-24, verbatim: "documents and programs should open in the centrt widget
… we need a flag for multi chat windows, no a label. the label for my center widget on my mixed desktop is now \"presentation\",
the left and right ones are agents, right one is curerntly stil special but should no longer be … new agent windows open in the
less crowded chat tab of any agents tabs"; Q-1715-ROLE "Widget ▾ menu": each widget's ▾ offers the role, changeable any time.

Every widget that holds tabs — the chat, a chat widget, a browser widget — is 'presentation' or 'agents'. Exactly one presentation
widget per desktop: the flag is one value, kept with the desktop's layout, and setting it on a widget moves it there:

    learned.json  __presentation__  "<widget id>"     (absent, or a widget no longer on the desk: today's guess)

Until he sets one, the presentation widget is today's guess (CFG-1689): the desktop's first browser widget by number — the page,
which sees their sizes, takes the largest (static/dock.js Dock.central). A widget that becomes another kind in its place
(aos/layout.py browser_to_chat) keeps the flag: its id is substituted throughout the layout. No imports from layout."""
import re

from . import chatwidgets, panes

KEY = "__presentation__"
CHAT = "chat"
BROWSER = "web:dock"   # the docked browser's tab (aos/dock.py TAB): a pane of it is a browser widget
ROLES = ("presentation", "agents")
_PANE = re.compile(r"^pane-(\d{1,4})$")
REFUSE_LAST = "this is the presentation widget — make another widget the presentation widget to move it"


def browsers(learned):
    """The desktop's browser widgets, by number."""
    keys = [k for k, r in panes.panes_of(learned).items() if r.get("tab") == BROWSER and _PANE.match(k)]
    return sorted(keys, key=lambda k: int(_PANE.match(k).group(1)))


def widgets(learned):
    """The widgets that take a role: the chat, its chat widgets, its browser widgets (a session's pane from before CFG-1494: none)."""
    return [CHAT, *sorted(chatwidgets.of(learned), key=lambda k: int(k.split("-")[1])), *browsers(learned)]


def chosen(learned):
    """The widget he flagged, while it is on the desk; else None."""
    v = learned.get(KEY) if isinstance(learned, dict) else None
    return v if isinstance(v, str) and v in widgets(learned) else None


def presentation(learned):
    """The presentation widget: his flag, else the first browser widget, else None (today's places)."""
    b = browsers(learned)
    return chosen(learned) or (b[0] if b else None)


def role_of(learned, wid):
    return "presentation" if wid == presentation(learned) else "agents"


def set_role(learned, wid, role):
    """(ok, learned, why not). presentation: the flag moves to that widget. agents: already one, nothing changes — refused for
    the presentation widget itself, so a desktop always has exactly one (the flag moves by setting it on another widget)."""
    if role not in ROLES:
        return False, learned, "a role, please: presentation or agents"
    if not isinstance(wid, str) or wid not in widgets(learned):
        return False, learned, "that is no widget of this desktop"
    if role == "presentation":
        return True, dict(learned, **{KEY: wid}), None
    if wid == presentation(learned):
        return False, learned, REFUSE_LAST
    return True, learned, None


def view(learned):
    """For the page: the widget he flagged (None: the page takes its own guess, the largest browser widget)."""
    return {"presentation": chosen(learned)}
