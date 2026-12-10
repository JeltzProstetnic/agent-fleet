"""The user's AFOS logo (CFG-1289, Q-1289-LOGO) and where the badge sits (Q-1289-WHERE, Q-1289-WEBTASK).

The DEV: the top-left badge shows the accumulated state of all personas under "its own symbol or logo that is picked by the user
as his AFOS logo". A grid of built-in marks in the shell's own visual style (the dark glass, the amber accent, the cyan
second accent) plus "Upload your own" (PNG, SVG or GIF, shown cropped round); the default is the active persona's face
(Q-1289-FACE, the DEV 2026-12-05 — first built with the AFOS mark as default, the amber glowing dot the top left always had). Kept in the shell's state dir: logo.json (the pick, the place) and the one upload
(logo-upload.<ext>). The place: top left (default), or the taskbar instead of / beside the host's Start menu — in the browser
either taskbar choice puts the badge at the left end of AFOS's own bottom bar, beside the desktop chip.
"""
import os
import re

from aos.seeds import load_json, save_json

BG, RING, ACC, ACC2, INK = "#1c2330", "#2a3342", "#f2b84b", "#6fc3c9", "#e8ecf2"
UPLOAD_MAX = 1024 * 1024   # one logo: a mark, not a photo
UPLOAD_TYPES = {"image/png": ".png", "image/gif": ".gif", "image/svg+xml": ".svg"}
UPLOAD_NAME = "logo-upload"
PLACES = [{"id": "topleft", "label": "Top left", "how": "the badge sits where the AFOS mark is now"},
          {"id": "taskbar", "label": "Taskbar, instead of the Start menu",
           "how": "natively the badge replaces the host's Start button; in the browser it sits at the left end of AFOS's bottom bar, beside the desktop chip"},
          {"id": "taskbar-beside", "label": "Taskbar, beside the Start menu",
           "how": "natively the badge sits beside the host's Start button; in the browser at the left end of AFOS's bottom bar, beside the desktop chip"}]
_SVG_BAD = re.compile(rb"<script|\bon[a-z]+\s*=|javascript:|<foreignObject|<iframe|<embed|<object|xlink:href\s*=\s*[\"']?\s*(?!#)", re.I)


def _disc(inner):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" width="64" height="64">'
            f'<circle cx="32" cy="32" r="31" fill="{BG}" stroke="{RING}" stroke-width="2"/>{inner}</svg>')


# the built-in marks: simple, in the shell's style; "afos" is the mark the top left has today (the glowing amber dot)
LOGOS = [
    ("afos", "AFOS mark", _disc(
        f'<defs><radialGradient id="g"><stop offset="0" stop-color="{ACC}" stop-opacity=".55"/><stop offset="1" stop-color="{ACC}" stop-opacity="0"/></radialGradient></defs>'
        f'<circle cx="32" cy="32" r="22" fill="url(#g)"/><circle cx="32" cy="32" r="9" fill="{ACC}"/>')),
    ("fleet", "Fleet", _disc(
        f'<path d="M32 17 L46 42 L18 42 Z" fill="none" stroke="{ACC2}" stroke-width="1.6" opacity=".8"/>'
        f'<circle cx="32" cy="17" r="5" fill="{ACC}"/><circle cx="46" cy="42" r="5" fill="{ACC}"/><circle cx="18" cy="42" r="5" fill="{ACC}"/>')),
    ("ring", "Ring", _disc(
        f'<circle cx="32" cy="32" r="16" fill="none" stroke="{ACC}" stroke-width="4" stroke-dasharray="78 23" stroke-linecap="round" transform="rotate(-60 32 32)"/>'
        f'<circle cx="32" cy="32" r="4" fill="{ACC2}"/>')),
    ("hex", "Hex", _disc(
        f'<path d="M32 13 L48.5 22.5 L48.5 41.5 L32 51 L15.5 41.5 L15.5 22.5 Z" fill="none" stroke="{ACC}" stroke-width="3" stroke-linejoin="round"/>'
        f'<circle cx="32" cy="32" r="5" fill="{ACC2}"/>')),
    ("spark", "Spark", _disc(
        f'<path d="M32 12 C34 26 38 30 52 32 C38 34 34 38 32 52 C30 38 26 34 12 32 C26 30 30 26 32 12 Z" fill="{ACC}"/>'
        f'<circle cx="32" cy="32" r="3" fill="{BG}"/>')),
    ("wave", "Wave", _disc(
        f'<path d="M14 36 C20 24 26 24 32 36 C38 48 44 48 50 36" fill="none" stroke="{ACC2}" stroke-width="3.5" stroke-linecap="round"/>'
        f'<path d="M14 44 H50" stroke="{ACC}" stroke-width="2.5" stroke-linecap="round" opacity=".9"/>')),
    ("tiles", "Tiles", _disc(
        f'<rect x="17" y="17" width="13" height="13" rx="3" fill="{ACC}"/><rect x="34" y="17" width="13" height="13" rx="3" fill="{ACC}" opacity=".75"/>'
        f'<rect x="17" y="34" width="13" height="13" rx="3" fill="{ACC}" opacity=".75"/><rect x="34" y="34" width="13" height="13" rx="3" fill="{ACC2}"/>')),
]
# Q-1289-FACE (the DEV 2026-12-05, after missing the Coordinator's picture top left: "Face as default logo"): the first
# choice and the default is the active persona's face. It has no mark of its own (url None): the page shows that persona's
# portrait, so the badge follows Coordinator → Companion. The marks above stay pickable.
PERSONA = "persona"
PERSONA_LABEL = "Active persona's face"
IDS = [PERSONA] + [i for i, _, _ in LOGOS]
SVG = {i: s for i, _, s in LOGOS}
DEFAULT = PERSONA


def _sniff(ctype, data):
    """The upload is what its type says: PNG and GIF by signature; an SVG is text that starts with <svg or <?xml and
    carries no script, handler, link-out or foreign content (it is drawn in an <img>, where none would run anyway)."""
    if ctype == "image/png":
        return data.startswith(b"\x89PNG\r\n\x1a\n")
    if ctype == "image/gif":
        return data[:6] in (b"GIF87a", b"GIF89a")
    head = data.lstrip()[:200].lower()
    return (head.startswith(b"<svg") or head.startswith(b"<?xml")) and b"<svg" in data[:4096].lower() and not _SVG_BAD.search(data)


class Store:
    def __init__(self, state_dir):
        self.dir = state_dir
        self.path = os.path.join(state_dir, "logo.json")

    def _load(self):
        d = load_json(self.path, {})
        d = d if isinstance(d, dict) else {}
        active = d.get("logo") if d.get("logo") in IDS or d.get("logo") == "upload" else DEFAULT
        place = d.get("place") if d.get("place") in {p["id"] for p in PLACES} else "topleft"
        return {"logo": active, "place": place}

    def upload_path(self):
        for ext in UPLOAD_TYPES.values():
            p = os.path.join(self.dir, UPLOAD_NAME + ext)
            if os.path.isfile(p):
                return p
        return None

    def upload_type(self):
        p = self.upload_path()
        return next((t for t, ext in UPLOAD_TYPES.items() if p and p.endswith(ext)), None)

    def view(self):
        d, up = self._load(), self.upload_path()
        active = d["logo"] if d["logo"] != "upload" or up else DEFAULT   # an upload that is gone: the default again
        url = "/api/logo/upload" if active == "upload" else None if active == PERSONA else f"/api/logo/{active}.svg"
        return {"active": active, "url": url, "upload": "/api/logo/upload" if up else None, "place": d["place"],
                "logos": [{"id": PERSONA, "label": PERSONA_LABEL, "url": None}]
                + [{"id": i, "label": l, "url": f"/api/logo/{i}.svg"} for i, l, _ in LOGOS], "places": PLACES}

    def brief(self):
        v = self.view()
        return {"active": v["active"], "url": v["url"], "place": v["place"]}

    def set(self, body):
        """POST /api/logo {"logo": "<id>" | "upload"} and/or {"place": "<id>"} → (ok, error)."""
        if not isinstance(body, dict) or not ({"logo", "place"} & set(body)):
            return False, "a logo or a place, please"
        d = self._load()
        if "logo" in body:
            if body["logo"] not in IDS and not (body["logo"] == "upload" and self.upload_path()):
                return False, "unknown logo"
            d["logo"] = body["logo"]
        if "place" in body:
            if body["place"] not in {p["id"] for p in PLACES}:
                return False, "unknown place: top left, taskbar, or taskbar beside the Start menu"
            d["place"] = body["place"]
        save_json(self.path, d)
        return True, None

    def upload(self, ctype, data):
        """A PNG, GIF or SVG of at most UPLOAD_MAX bytes becomes the one upload and the active logo → (status, error)."""
        if ctype not in UPLOAD_TYPES:
            return 415, "png, gif or svg only"
        if len(data) > UPLOAD_MAX:
            return 413, f"a logo larger than {UPLOAD_MAX // 1024} KB"
        if not _sniff(ctype, data):
            return 400, "not a " + ctype.split("/")[1].replace("+xml", "").upper() + (" without script" if ctype == "image/svg+xml" else "")
        os.makedirs(self.dir, exist_ok=True)
        for ext in UPLOAD_TYPES.values():
            try:
                os.remove(os.path.join(self.dir, UPLOAD_NAME + ext))
            except OSError:
                pass
        with open(os.path.join(self.dir, UPLOAD_NAME + UPLOAD_TYPES[ctype]), "wb") as fh:
            fh.write(data)
        d = self._load()
        d["logo"] = "upload"
        save_json(self.path, d)
        return 200, None
