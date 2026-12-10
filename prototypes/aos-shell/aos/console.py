"""The console view's look, kept per user (CFG-1324, UN-129).

The DEV 2026-12-06: "i need font size IN the console to be the size of the font in the textbox i am writing into and some
controls/settings like colors, font sizes, background opacity and color". Q-1324-COLOURS: a colour each for his lines (user),
the assistant's text, tool calls and tool results, a background colour and an opacity; "reset" returns everything to the theme.

Kept in the shell's state dir (console.json, beside logo.json and the persona brains). Every setting is null until the user
sets it: null means the theme's value — and for the text size, the input box's computed size, which only the page knows
(Q-1324-WHERE: the default console size is the input box's).

CFG-1362 (the DEV 2026-12-08: "font size settings in console view should be stored per machine, not global"): the page keeps the
settings per device (its browser's localStorage, static/conprefs-ui.js) and no longer writes this file; console.json is the
starting point a device without its own takes once (the value kept before CFG-1362, carried in /api/state as `console`).
"""
import os

from aos.seeds import load_json, save_json

FILE = "console.json"
KINDS = ("user", "assistant", "tool", "result")      # the line kinds the console draws (static/app.js, the console view)
COLORS = KINDS + ("bg",)
THEME = {"user": "#e8ecf2", "assistant": "#c9d3e2", "tool": "#6fc3c9", "result": "#7c879a", "bg": "#0a0c10", "opacity": 1}
SIZE_MIN, SIZE_MAX = 8, 40   # px: below 8 nothing is readable; above 40 a line is a headline
HEX = set("0123456789abcdef")


def _hex(v):
    """'#rrggbb' in any case → lower case; anything else → None."""
    if isinstance(v, str) and len(v) == 7 and v[0] == "#" and set(v[1:].lower()) <= HEX:
        return v.lower()
    return None


def _size(v):
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not SIZE_MIN <= v <= SIZE_MAX:
        return None
    v = round(float(v), 1)
    return int(v) if v == int(v) else v


def _opacity(v):
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not 0 <= v <= 1:
        return None
    v = round(float(v), 2)
    return int(v) if v == int(v) else v


EMPTY = {"size": None, **{k: None for k in COLORS}, "opacity": None}


class Store:
    def __init__(self, state_dir):
        self.dir = state_dir
        self.path = os.path.join(state_dir, FILE)

    def _load(self):
        d = load_json(self.path, {})
        d = d if isinstance(d, dict) else {}
        out = dict(EMPTY)
        out["size"] = _size(d.get("size"))
        for k in COLORS:
            out[k] = _hex(d.get(k))
        out["opacity"] = _opacity(d.get("opacity"))
        return out

    def view(self):
        """GET /api/console and /api/state["console"]: every setting (null = the theme's), the theme, whether any is set."""
        d = self._load()
        return dict(d, theme=dict(THEME), custom=any(v is not None for v in d.values()))

    def set(self, body):
        """POST /api/console: {"size": px|null, "<kind>": "#rrggbb"|null, "bg": "#rrggbb"|null, "opacity": 0..1|null} in any
        combination, or {"reset": true} → (ok, error). A refused body changes nothing."""
        if not isinstance(body, dict) or not body:
            return False, "a size, a colour, an opacity, or reset"
        if "reset" in body:
            if body != {"reset": True}:
                return False, "reset: true, alone"
            save_json(self.path, dict(EMPTY))
            return True, None
        d = self._load()
        for k, v in body.items():
            if k == "size":
                if v is not None and _size(v) is None:
                    return False, f"a text size between {SIZE_MIN} and {SIZE_MAX} px"
                d[k] = None if v is None else _size(v)
            elif k in COLORS:
                if v is not None and _hex(v) is None:
                    return False, f"{k}: a colour as #rrggbb"
                d[k] = None if v is None else _hex(v)
            elif k == "opacity":
                if v is not None and _opacity(v) is None:
                    return False, "an opacity between 0 and 1"
                d[k] = None if v is None else _opacity(v)
            else:
                return False, f"unknown setting: {k}"
        save_json(self.path, d)
        return True, None
