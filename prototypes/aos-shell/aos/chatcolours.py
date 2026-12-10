"""Each persona's chat colours (CFG-1396).

The DEV 2026-12-09, paraphrased: "i want configurable chat colors per persona and (later, p3) per real person. <the
companion> goes dark pink like the <companion> persona lable in the statusline. <an installation's medical member> gets a
blue different to my current own blue, maybe more cyan, legal advisors get light red, more like orange, so it doesnt conflict
with error text. <the coder> gets brown, <the designer> gets bright green"; then "<the local coordinator> gets black on white
background, we need background color also configurable per persona and person".
His answers: a reply's name label and text carry the persona's text colour; a background colour, where set, is the reply's
bubble (the local Coordinator's by default); one setting, set in Settings › Personas and in the persona's own ▾; the
Coordinator gold; a persona without a colour keeps today's look until he picks one.

Kept in the shell's state dir beside the other persona preferences (persona-names.json, persona-brains.json, voices.json):
chat-colours.json {"personas": {key: {"text": "#rrggbb", "bg": "#rrggbb"}}, "people": {...}}. Only what he set is stored —
a missing value is the persona's default (DEFAULTS), and a persona without one draws as today (THEME). The "people" half is
the per-person colours of CFG-1397 (P3, later): same shape, carried untouched until then.

The defaults, each checked by tests/test_chat_colours.py for WCAG contrast >= 4.5:1 on its own background:
  coordinator   #f9f1a5  what his terminal (Windows Terminal, Campbell) draws the statusline's bright-yellow label in
  companion     #ff00e1  the statusline's pink (ANSI 95 = Campbell brightPurple #b4009e, hue 307°) lightened to 4.8:1 —
                         the label's own shade reads at 2.6:1 on a reply
  legal         #ff9a5c  light red leaning orange (hue 23°), clear of the error red #e5534b and the warning #e07a6b
  coder         #bd8c62  brown, light enough to read
  designer      #4ade80  bright green
An installation's overlay adds defaults for its own members (aos/overlay.py "chat_colours") — e.g. a local coordinator
black on white (the DEV: "black on white background"), a second legal member in LEGAL, a medical member in a cyan-leaning
blue (hue 199°) far from the user's own messages' #2b3a52.
"""
import os
import re

from aos import overlay
from aos.seeds import load_json, save_json

FILE = "chat-colours.json"
FIELDS = ("text", "bg")
THEME = {"text": "#e8ecf2", "bg": "#1c2330"}   # a reply today: var(--ink) on var(--bg2) (static/style.css .msg.ai)
LEGAL = "#ff9a5c"
DEFAULTS = {
    "coordinator": {"text": "#f9f1a5", "bg": None},
    "companion": {"text": "#ff00e1", "bg": None},
    "designer": {"text": "#4ade80", "bg": None},
    "coder": {"text": "#bd8c62", "bg": None},
    "legal": {"text": LEGAL, "bg": None},
}


def defaults():
    """The default colours per persona: the core's, then the overlay's for its own members (aos/overlay.py)."""
    own = overlay.get("chat_colours", {})
    return dict(DEFAULTS, **{k: v for k, v in own.items() if isinstance(v, dict)}) if isinstance(own, dict) else dict(DEFAULTS)
_KEY = re.compile(r"^[a-z0-9][a-z0-9-]{0,39}$")
_HEX = set("0123456789abcdef")


def _hex(v):
    """'#rrggbb' in any case → lower case; anything else → None."""
    if isinstance(v, str) and len(v) == 7 and v[0] == "#" and set(v[1:].lower()) <= _HEX:
        return v.lower()
    return None


def _luminance(h):
    def lin(c):
        c = c / 255
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    r, g, b = (int(h[i:i + 2], 16) for i in (1, 3, 5))
    return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)


def contrast(a, b):
    """WCAG 2 contrast ratio of two '#rrggbb' colours, 1..21, either order."""
    hi, lo = sorted((_luminance(a), _luminance(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


def _clean(raw):
    """{key: {field: hex}} with only valid keys and colours — what he set."""
    out = {}
    for k, v in (raw.items() if isinstance(raw, dict) else ()):
        if isinstance(k, str) and _KEY.match(k) and isinstance(v, dict):
            c = {f: _hex(v.get(f)) for f in FIELDS if _hex(v.get(f))}
            if c:
                out[k] = c
    return out


class Store:
    def __init__(self, state_dir):
        self.path = os.path.join(state_dir, FILE)

    def _load(self):
        d = load_json(self.path, {})
        d = d if isinstance(d, dict) else {}
        people = d.get("people")
        return {"personas": _clean(d.get("personas")), "people": people if isinstance(people, dict) else {}}

    def view(self, team):
        """GET /api/chat-colours and /api/state["chat_colours"]. team: [{key, name, role, sub_of}] (the server's team(), the
        names he gave them). Per persona its colours now (text / bg: what he set, else the default, else null = today's look),
        its default and whether he set anything; `speakers`: {lower-case name: key} — the name a session reply opens with
        (**Companion** — …) → whose reply it is; a sub-persona (the local Coordinator) is never a session's voice."""
        d, own_defaults = self._load(), defaults()
        personas, speakers = {}, {}
        for t in team:
            key, own = t["key"], d["personas"].get(t["key"], {})
            dflt = own_defaults.get(key, {"text": None, "bg": None})
            personas[key] = {"name": t["name"], "role": t.get("role"), "text": own.get("text") or dflt["text"],
                             "bg": own.get("bg") or dflt["bg"], "default": dict(dflt), "custom": bool(own)}
            if not t.get("sub_of"):
                speakers[t["name"].lower()] = key
        return {"theme": dict(THEME), "personas": personas, "speakers": speakers, "people": {}}

    def set(self, body, keys=None):
        """POST /api/chat-colours: {"persona": key, "text": "#rrggbb"|null, "bg": "#rrggbb"|null} (either or both; null = back
        to her default) or {"persona": key, "reset": true} → (ok, error). keys: the personas there are (None: any well-formed
        key). A refused body changes nothing."""
        if not isinstance(body, dict) or not body:
            return False, "a persona and a colour, or reset"
        key = body.get("persona")
        if not isinstance(key, str) or not _KEY.match(key) or (keys is not None and key not in keys):
            return False, "unknown persona"
        rest = {k: v for k, v in body.items() if k != "persona"}
        if not rest:
            return False, "a text or background colour, or reset"
        d = self._load()
        own = dict(d["personas"].get(key, {}))
        if "reset" in rest:
            if rest != {"reset": True}:
                return False, "reset: true, alone"
            own = {}
        else:
            for k, v in rest.items():
                if k not in FIELDS:
                    return False, f"unknown setting: {k}"
                if v is not None and _hex(v) is None:
                    return False, f"{k}: a colour as #rrggbb"
                if v is None:
                    own.pop(k, None)
                else:
                    own[k] = _hex(v)
        if own:
            d["personas"][key] = own
        else:
            d["personas"].pop(key, None)
        save_json(self.path, d)
        return True, None
