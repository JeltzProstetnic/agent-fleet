"""Where a recent file lives decides its document category (UN-101, Q-RECENT-DESK, CFG-1239).

The DEV: a recent file belongs to a desktop's category "by where it lives" — per category a list of places (on a home
PC the work projects' folders; on an office PC the employer's OneDrive / SharePoint folders). The places live in
state/category-places.json, {category: [Windows path prefixes]}; until the user has one, the tracked example
assets/category-places.example.json stands in. Onboarding will prefill the file with the AI's help (CFG-1220).

A place matches a file at it or below it, in any case and with either slash; \\\\wsl$\\ and \\\\wsl.localhost\\ are the
same place. DMS documents are not matched by their Storage column: it names storage aliases (nas:/, fedora:/), not paths.
"""
import json


def _norm(path):
    p = (path or "").strip().replace("/", "\\").lower()
    if p.startswith("\\\\wsl$\\"):
        p = "\\\\wsl.localhost\\" + p[len("\\\\wsl$\\"):]
    return p.rstrip("\\") + "\\"


def clean(data):
    """{category: [places]} from the file's JSON: only non-empty path strings count; a note ("_about") and any other
    shape are left out, and a category left without places is no category here."""
    if not isinstance(data, dict):
        return {}
    out = {}
    for cat, ps in data.items():
        if isinstance(cat, str) and cat and not cat.startswith("_") and isinstance(ps, list):
            kept = [p for p in ps if isinstance(p, str) and p.strip()]
            if kept:
                out[cat] = kept
    return out


def load(path, example):
    """The user's places, else the example's; a file that cannot be read or parsed counts as missing."""
    for p in (path, example):
        try:
            with open(p or "", encoding="utf-8") as fh:
                return clean(json.load(fh))
        except (OSError, ValueError):
            continue
    return {}


def categories_of(target, places):
    """The categories one of whose places holds this file (or is this folder), sorted."""
    if not (target or "").strip():
        return []
    t = _norm(target)
    return sorted(c for c, ps in places.items() if any(t.startswith(_norm(p)) for p in ps))
