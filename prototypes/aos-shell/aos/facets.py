"""A desktop's filter (UN-079, Q-079-FILTER): visible, editable facets the fleet already knows — project families (the
registry's Parent column), people groups (contacts.md's sections and WhatsApp), calendar sources (Outlook vs the fleet
calendar) and document categories (the DMS catalogs) — plus the items the user sent there by shift-click (Q-079-SHIFT: "the
item is added to that desktop's filter as an explicit include"). None = no restriction; a list = only these. Applied on
the server where the items are assembled, so every widget, the Start menu and the calendar agree.

Simple sentences become facets deterministically — "only work", "no work", "private only", "only research" — and
"private" is everything that is not work. The work family's word is "work" unless the installation's overlay names its
own (aos/overlay.py "work": {"word", "label", "calendar"}). Any other sentence is for the Coordinator, later.
"""
import re

from aos import corrections, overlay
from aos.sources import slug

KINDS = ("families", "groups", "calendars", "categories")
# the calendar merges a work Outlook feed with the fleet calendar and its text carries no source, so the fleet calendar's
# "@project" title convention (knowledge/fleet-calendar.md) is what tells them apart (calendar.py)
CALENDARS = [{"id": "outlook", "label": "Outlook"}, {"id": "fleet", "label": "Fleet calendar"}]
TITLES = {"families": "projects", "groups": "people", "calendars": "calendar", "categories": "documents"}
PRIVATE, WORK = "private", "work"
# a persona's own desktops (UN-107, CFG-1252: a legal advisor for work matters on work-only desktops, another for private
# matters on every other — an overlay's choice; the core's team is on every desktop)
WORK_ONLY, NOT_WORK_ONLY = "work-only", "not-work-only"


def work_word():
    """The word that names the work family: the overlay's (e.g. its employer's name), else "work"."""
    w = overlay.get("work", {})
    return (w.get("word") if isinstance(w, dict) else None) or WORK


def calendars():
    """The calendar sources, the Outlook one under the overlay's label when it names one."""
    w = overlay.get("work", {})
    label = w.get("calendar") if isinstance(w, dict) else None
    return [dict(c, label=label) if c["id"] == "outlook" and label else dict(c) for c in CALENDARS]
INCLUDE_MAX, ID_MAX, MIN_NAME = 400, 200, 4
_SENTENCE = re.compile(r"^\s*(?:(?:show|display|filter)\s+)?(?:(only|just)\s+(.+?)|(.+?)\s+only|(no|without)\s+(.+?))\s*[.!]*\s*$", re.I)


def empty():
    return {k: None for k in KINDS} | {"include": []}


def _strings(v):
    return isinstance(v, list) and all(isinstance(x, str) for x in v)


def normalize(f):
    """A filter from the wire, or None when it is not one: None or a list of strings per facet, a list of ids to
    include; a missing part is unrestricted, an unknown part refuses the whole."""
    if not isinstance(f, dict) or any(k not in KINDS and k != "include" for k in f):
        return None
    out = empty()
    for k in KINDS:
        v = f.get(k)
        if v is not None and not _strings(v):
            return None
        out[k] = None if v is None else list(dict.fromkeys(v))
    inc = f.get("include", [])
    if not _strings(inc) or len(inc) > INCLUDE_MAX or any(not 0 < len(x) <= ID_MAX for x in inc):
        return None
    out["include"] = list(dict.fromkeys(inc))
    return out


def family_of(projects):
    """Every project's top ancestor by the registry's Parent column (an unknown parent ends the chain)."""
    by = {p["name"]: p for p in projects}
    out = {}
    for p in projects:
        q, n = p, 0
        while q.get("parent") in by and n < 12:
            q, n = by[q["parent"]], n + 1
        out[p["name"]] = q["name"]
    return out


def known(projects, categories):
    """The facet values the editor offers, with the words a sentence may name them by (a family also by its type)."""
    names = {p["name"] for p in projects}
    fams = [{"id": p["name"], "label": p["name"], "text": f"{p['name']} {p.get('type') or ''}".strip()}
            for p in projects if not p.get("parent") or p["parent"] not in names]
    # the work word also names the work group (the overlay's "work_group", "Colleagues" by default) and the Outlook
    # calendar, so "work only" keeps the colleagues and the work calendar and "private only" leaves them out
    wg, ww = overlay.get("work_group", "Colleagues"), work_word()
    grps = [dict({"id": g, "label": g}, **({"text": ww} if g == wg else {})) for g in groups()]
    cals = [dict(c, text=ww) if c["id"] == "outlook" else c for c in calendars()]
    return {"families": fams, "groups": grps, "calendars": cals,
            "categories": [{"id": c, "label": c} for c in categories]}


def _ok(values, value):
    return values is None or value in values


def included(f, item_id):
    return item_id in (f.get("include") or [])


def project_ok(f, name, fam):
    return included(f, "project:" + name) or _ok(f["families"], fam.get(name, name))


def person_ok(f, p):
    return included(f, p["id"]) or _ok(f["groups"], p.get("group"))


def doc_ok(f, d):
    """A catalog document: by its category, or because one of its labels was sent to this desktop."""
    return _ok(f["categories"], d.get("category")) or any(included(f, "topic:" + t) for t in d.get("tags", []))


def recent_ok(f, r, placed):
    """A recent file (UN-101, CFG-1239) goes by where it lives: shown when a category of its place (r["categories"],
    aos/places.py) is on this desktop. A file in no known place counts for the categories that have no places yet
    (placed = the categories that have some), so "work only" hides the pictures and "private only" keeps them; once
    every category has places it is hidden on any desktop that filters documents. Mixed shows all; an include always."""
    if included(f, r["id"]) or f["categories"] is None:
        return True
    cats = r.get("categories") or []
    if cats:
        return any(c in f["categories"] for c in cats)
    return any(c not in placed for c in f["categories"])


def one_family(f):
    """The one project family this desktop shows when its filter names exactly one (UN-101, CFG-1240), else None: the
    Projects widget then shows that family's projects as their own tiles."""
    fams = f.get("families")
    return fams[0] if isinstance(fams, list) and len(fams) == 1 else None


def work_families(known_):
    """The project families the work word names — what "copy as work only" and "only <work>" keep."""
    return set((only(known_, work_word()) or {}).get("families") or [])


def work_only(f, known_):
    """A desktop that shows work project families and no other (UN-107, CFG-1252): "copy as work only", "only <work>", a
    desktop based on a work project. Mixed (no restriction), private only, a desktop with any family that is not work's, or
    with no project at all, is not. A family the registry no longer knows shows nothing: not counted."""
    fams = f.get("families")
    if fams is None:
        return False
    shown = set(fams) & {v["id"] for v in known_["families"]}
    return bool(shown) and shown <= work_families(known_)


def persona_ok(work_desk, p):
    """A persona with its own desktops (p["desks"]) shows only there; every other persona everywhere (UN-107, CFG-1252)."""
    w = p.get("desks")
    return w is None or (w == WORK_ONLY and work_desk) or (w == NOT_WORK_ONLY and not work_desk)


def groups():
    """The people groups a desktop can filter by: contacts.md's sections (the overlay's, else the core's), then WhatsApp."""
    return corrections.groups()


def event_ok(f, e, fam):
    """A calendar entry that names a project goes with that project's family; any other with its calendar."""
    if included(f, e.get("id")):
        return True
    if e.get("project"):
        return _ok(f["families"], fam.get(e["project"], e["project"]))
    return _ok(f["calendars"], e.get("source"))


def _match(word, v):
    w = word.lower()
    return w in v["id"].lower() or w in v["label"].lower() or w in v.get("text", "").lower()


def only(known_, word):
    """Each facet reduced to the values named by the word; None when nothing anywhere is called that."""
    out = {k: [v["id"] for v in known_[k] if _match(word, v)] for k in KINDS}
    return dict(out, include=[]) if any(out.values()) else None


def without(known_, word):
    """Each facet reduced to the values NOT named by the word (a facet nothing matched in stays unrestricted)."""
    if word.lower() == PRIVATE:
        return only(known_, work_word())
    hit = only(known_, word)
    if hit is None:
        return None
    return {k: [v["id"] for v in known_[k] if v["id"] not in hit[k]] if hit[k] else None for k in KINDS} | {"include": []}


def preset(known_, word):
    """A preset or a word: "work" (the preset) is the work word; any word ("research") restricts to what is called that;
    "private" is everything but work."""
    if word.lower() == PRIVATE:
        return without(known_, work_word())
    return only(known_, work_word() if word.lower() == WORK else word)


def parse_sentence(text):
    """("only" | "no", word) for a simple filter sentence, else None."""
    m = _SENTENCE.match(text or "")
    if not m:
        return None
    only_, w1, w2, no_, w3 = m.groups()
    return ("no", w3.strip().lower()) if no_ else ("only", (w1 or w2).strip().lower())


def apply_sentence(known_, text):
    """A filter for a simple sentence; the unknown word for one that names nothing known; None for no filter sentence."""
    p = parse_sentence(text)
    if not p:
        return None
    mode, word = p
    f = preset(known_, word) if mode == "only" else without(known_, word)
    return f if f is not None else word


def describe(f):
    parts = [f"{TITLES[k]}: {', '.join(f[k]) or 'none'}" for k in KINDS if f[k] is not None]
    return "; ".join(parts) if parts else "everything"


def names_in(text, names):
    """The project names a free text mentions as whole words, any case; names shorter than four letters never count."""
    words = set(re.findall(r"[a-z0-9][a-z0-9_.-]*", (text or "").lower()))
    return {n for n in names if len(n) >= MIN_NAME and n.lower() in words}


def for_project(project, fam, people, docs):
    """"New desktop based on this project": its family; the people whose contact row names a project of the family;
    the labels (tags) that are a project of the family; nothing else of people, calendar and documents."""
    family = fam.get(project, project)
    members = {n for n, r in fam.items() if r == family} | {project}
    slugs = {slug(m) for m in members}
    ppl = sorted(p["id"] for p in people if names_in(p.get("text", ""), members))
    tags = sorted({t for d in docs for t in d.get("tags", []) if t in slugs})
    return dict(empty(), families=[family], groups=[], calendars=[], categories=[],
                include=ppl + ["topic:" + t for t in tags])
