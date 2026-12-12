"""Desktops (UN-079): saved layouts with their own filters, pins, chat tabs and learned weights, switched from the far
left of the taskbar. The DEV (Q-079-STATE, "everything own"): each desktop owns its layout, filter, pins, open chat tabs and
the weights learned from use on it; shared by all are the people, projects, documents and calendar themselves, his
corrections (people.json), portraits (photos/), the WhatsApp and LinkedIn data, seeds, onboarding answers and the
Coordinator chat.

    state/desktops.json                   {"active": id, "order": [ids], "desktops": {id: {name, icon, filter, tabs, active_tab, labels, aliases, closed}}}
    state/desktops/<id>/learned.json      weights, pins, hidden items, the UN-073 grid — what learned.json held before
    state/desktops/<id>/events.jsonl      the clicks on this desktop: its use
    state/desktops/<id>/pinned_docs.json  the pinned documents' records
    state/desktops/<id>/baskets.json      its baskets (CFG-1273, aos/baskets.py)

First start: today's single state becomes the default desktop ("Mixed"), once; the old files stay beside it as
*.pre-desktops and are never read again. Second migration (UN-084, index version 2): every desktop that already has
learned state gets its layout mode written down — Mixed on Mosaic, every other on Columns — so what the user sees after the
merge is decided once and a later change of defaults never flips a desktop he had arranged.
"""
import copy
import os
import re
import secrets
import shutil

from aos import facets, labwall, layout, websites
from aos.seeds import load_json, save_json

INDEX = "desktops.json"
DEFAULT = layout.DEFAULT_DESKTOP
VERSION = 2   # 1: desktops; 2: the layout mode written per desktop (UN-084)
OWN_FILES = ("learned.json", "events.jsonl", "pinned_docs.json", "baskets.json")   # baskets: CFG-1273, a copy brings them along
ICONS = ("home", "briefcase", "user", "flask", "star", "book", "heart", "bolt", "globe", "music")
NAME_MAX, TABS_MAX, TAB_MAX, LABEL_MAX, ALIASES_MAX = 40, 30, 80, 120, 50
CLOSED_MAX, CLOSED_JOBS_MAX, SID_MAX, JOB_KEY_MAX = 60, 60, 120, 200   # the 'closed until' memory (CFG-1333)
BACKUP = ".pre-desktops"
_EMPTY = re.compile(r"^empty-\d+$")


def _name(v):
    n = " ".join(v.split()) if isinstance(v, str) else ""
    return n if 0 < len(n) <= NAME_MAX else None


def _aliases(v):
    """A desktop's display aliases, {project name: what the page draws instead} (the DEV via the coordinator 2026-12-04: on
    his Private desktop one project is drawn under a shorter name); only valid pairs are kept."""
    if not isinstance(v, dict):
        return {}
    pairs = [(k, _name(a)) for k, a in v.items() if isinstance(k, str) and 0 < len(k) <= facets.ID_MAX]
    return dict([(k, a) for k, a in pairs if a][:ALIASES_MAX])


def _closed_record(v):
    """One project's 'closed until' record (CFG-1333): {"sid": the live session's identity when its tab was closed, or None;
    "jobs": the keys of the jobs that ran then} — valid, or None."""
    if not isinstance(v, dict) or "sid" not in v or "jobs" not in v:
        return None
    sid, jobs = v["sid"], v["jobs"]
    if not (sid is None or (isinstance(sid, str) and 0 < len(sid) <= SID_MAX)):
        return None
    if not isinstance(jobs, list) or len(jobs) > CLOSED_JOBS_MAX or not all(isinstance(k, str) and 0 < len(k) <= JOB_KEY_MAX for k in jobs):
        return None
    return {"sid": sid, "jobs": list(jobs)}


def _closed(v, strict):
    """The desktop's memory of the tabs closed while their project had a live session or running jobs (CFG-1333), {project:
    record}. strict (a client's write): None unless every record is valid; lenient (the file): the valid records."""
    if not isinstance(v, dict) or (strict and len(v) > CLOSED_MAX):
        return None if strict else {}
    out = {}
    for k, rec in list(v.items())[:CLOSED_MAX]:
        r = _closed_record(rec) if isinstance(k, str) and 0 < len(k) <= TAB_MAX else None
        if r is None and strict:
            return None
        if r is not None:
            out[k] = r
    return out


def _record(name, icon, filt=None, tabs=None, active_tab=None, labels=None, aliases=None, closed=None):
    return {"name": name, "icon": icon, "filter": filt or facets.empty(), "tabs": list(tabs or []),
            "active_tab": active_tab, "labels": dict(labels or {}), "aliases": _aliases(aliases), "closed": _closed(closed, False)}


def _clean(rec):
    """A record from the file with every part valid (a hand edit or an older file never breaks the desk)."""
    rec = rec if isinstance(rec, dict) else {}
    tabs = rec.get("tabs")
    labels = rec.get("labels")
    return _record(_name(rec.get("name")) or "Desktop", rec.get("icon") if rec.get("icon") in ICONS else "home",
                   facets.normalize(rec.get("filter")) or facets.empty(),
                   [t for t in tabs if isinstance(t, str)] if isinstance(tabs, list) else [],
                   rec.get("active_tab") if isinstance(rec.get("active_tab"), str) else None,
                   {k: v for k, v in labels.items() if isinstance(k, str) and isinstance(v, str)} if isinstance(labels, dict) else {},
                   rec.get("aliases"), rec.get("closed"))


def _free(path):
    n, out = 0, path
    while os.path.exists(out):
        n += 1
        out = f"{path}.{n}"
    return out


def is_empty_id(widget):
    return isinstance(widget, str) and bool(_EMPTY.match(widget))


def copy_widget(src, dst, widget):
    """The widget as the source desktop shows it, onto the destination's learned state (the DEV: shift-click on a widget's
    header copies that widget there): shown, in the same column, at the same taught size; an empty one: one more."""
    if is_empty_id(widget):
        return layout.add_empty(dst)[0] if widget in src.get("__empty__", []) else dst
    if websites.is_web_id(widget):   # a website widget (CFG-1230): a new one there on the same address, in the same column
        w = websites.webs(src).get(widget)
        out, wid = websites.add(dst, w.get("preset"), w["url"]) if w else (dst, None)
        side = src.get("__side__", {}).get(widget)
        return layout.place(out, wid, side) if wid and side else out
    if labwall.is_lab_id(widget):   # a lab widget (CFG-1313): a new one of its kind there, in the same column
        kind = labwall.labs(src).get(widget)
        out, wid = labwall.add(dst, kind) if kind else (dst, None)
        side = src.get("__side__", {}).get(widget)
        return layout.place(out, wid, side) if wid and side else out
    if widget not in layout.MOVABLE:
        return dst
    out = dict(dst)
    if "__hidden__" in dst:
        out["__hidden__"] = [h for h in dst["__hidden__"] if h != "area:" + widget]
    if "area:" + widget in src:
        out["area:" + widget] = src["area:" + widget]
    side = src.get("__side__", {}).get(widget)
    return layout.place(out, widget, side) if side else out


class Desktops:
    def __init__(self, state_dir):
        self.dir = state_dir
        self.migrate()
        self.migrate_modes()

    def index_path(self):
        return os.path.join(self.dir, INDEX)

    def path(self, did, name):
        return os.path.join(self.dir, "desktops", did, name)

    def migrate(self):
        """Once: the single state of today becomes the default desktop and the old files stay as *.pre-desktops. True
        when it ran; a later stray file at the old place is left alone."""
        if os.path.exists(self.index_path()):
            return False
        os.makedirs(self.path(DEFAULT, ""), exist_ok=True)
        for f in OWN_FILES:
            src = os.path.join(self.dir, f)
            if os.path.isfile(src):
                shutil.copy2(src, self.path(DEFAULT, f))
                os.replace(src, _free(src + BACKUP))
        self.save({"active": DEFAULT, "order": [DEFAULT], "desktops": {DEFAULT: _record("Mixed", "home")}, "version": VERSION})
        return True

    def migrate_modes(self):
        """Once (index version 2): every desktop with learned state gets its mode written — Mixed on Mosaic, the others
        on Columns (UN-084). True when it ran; a desktop without a learned.json keeps the default without a file."""
        d = self.load()
        if d["version"] >= VERSION:
            return False
        for did in d["desktops"]:
            path = self.path(did, "learned.json")
            learned = load_json(path, None)
            if isinstance(learned, dict) and learned.get("__mode__") not in layout.MODES:
                save_json(path, dict(learned, __mode__=layout.default_mode(did)))
        self.save(dict(d, version=VERSION))
        return True

    def migrate_aliases(self, by_name):
        """Once per desktop: a desktop called one of by_name's names whose record in the file has never held aliases gets
        those (an installation's overlay names them, aos/overlay.py "desk_aliases"). Every save writes the key, so a later removal stays
        removed. True when it changed the file."""
        raw = load_json(self.index_path(), None)
        raw = raw.get("desktops") if isinstance(raw, dict) else None
        if not isinstance(raw, dict):
            return False
        d, hit = self.load(), False
        for did, rec in d["desktops"].items():
            old = raw.get(did)
            if isinstance(old, dict) and "aliases" not in old and rec["name"] in by_name:
                rec["aliases"], hit = _aliases(by_name[rec["name"]]), True
        if hit:
            self.save(d)
        return hit

    def load(self):
        d = load_json(self.index_path(), None)
        d = d if isinstance(d, dict) else {}
        raw = d.get("desktops") if isinstance(d.get("desktops"), dict) else {}
        desks = {k: _clean(v) for k, v in raw.items() if isinstance(k, str) and k}
        desks.setdefault(DEFAULT, _record("Mixed", "home"))
        order = [x for x in d.get("order", []) if x in desks] if isinstance(d.get("order"), list) else []
        order = [DEFAULT] + [x for x in dict.fromkeys(order + list(desks)) if x != DEFAULT]
        version = d.get("version") if isinstance(d.get("version"), int) and not isinstance(d.get("version"), bool) else 1
        return {"active": d.get("active") if d.get("active") in desks else DEFAULT, "order": order, "desktops": desks, "version": version}

    def mode(self, did=None):
        """The desktop's layout mode: its own choice, else its default (Mixed: mosaic, every other: columns)."""
        did = did or self.active()
        learned = load_json(self.path(did, "learned.json"), None)
        return layout.mode_of(learned if isinstance(learned, dict) else {}, did)

    def save(self, d):
        save_json(self.index_path(), d)

    def active(self):
        return self.load()["active"]

    def filter_of(self, did=None):
        d = self.load()
        return d["desktops"].get(did or d["active"], {}).get("filter") or facets.empty()

    def view(self):
        d = self.load()
        a = d["desktops"][d["active"]]
        return {"active": d["active"], "filter": a["filter"], "tabs": a["tabs"], "active_tab": a["active_tab"], "labels": a["labels"],
                "aliases": a["aliases"], "closed": a["closed"],
                "list": [{"id": i, "name": d["desktops"][i]["name"], "icon": d["desktops"][i]["icon"], "default": i == DEFAULT} for i in d["order"]]}

    def _edit(self, did, fn):
        d = self.load()
        if did not in d["desktops"] or fn(d, d["desktops"][did]) is False:
            return False
        self.save(d)
        return True

    def switch(self, did):
        return self._edit(did, lambda d, _: d.__setitem__("active", did))

    def fork(self, src, name, icon, filt=None, labels=None, aliases=None):
        """A copy of src — layout, weights, use, pins, tabs, filter (or the given one) and display aliases (or the given
        ones) — opened at once; its id. The copy starts on its own default mode (Columns: the DEV, Q-084-SWITCH, "every other
        desktop on Columns"); the source's mosaic arrangement comes along for when it is switched."""
        d = self.load()
        if src not in d["desktops"] or not _name(name) or icon not in ICONS:
            return None
        new = "d-" + secrets.token_hex(4)
        os.makedirs(self.path(new, ""), exist_ok=True)
        for f in OWN_FILES:
            if os.path.isfile(self.path(src, f)):
                shutil.copy2(self.path(src, f), self.path(new, f))
        learned = load_json(self.path(new, "learned.json"), None)
        if isinstance(learned, dict) and "__mode__" in learned:
            save_json(self.path(new, "learned.json"), {k: v for k, v in learned.items() if k != "__mode__"})
        s = d["desktops"][src]
        d["desktops"][new] = _record(_name(name), icon, copy.deepcopy(filt if filt is not None else s["filter"]),
                                     s["tabs"], s["active_tab"], labels if filt is not None else s["labels"],
                                     aliases if aliases is not None else s["aliases"], copy.deepcopy(s["closed"]))
        d["order"].append(new)
        d["active"] = new
        self.save(d)
        return new

    def rename(self, did, name):
        return bool(_name(name)) and self._edit(did, lambda _, r: r.__setitem__("name", _name(name)))

    def set_icon(self, did, icon):
        return icon in ICONS and self._edit(did, lambda _, r: r.__setitem__("icon", icon))

    def delete(self, did):
        """(ok, why not). The DEV: delete — never the default."""
        if did == DEFAULT:
            return False, "the default desktop stays"
        d = self.load()
        if did not in d["desktops"]:
            return False, "unknown desktop"
        del d["desktops"][did]
        d["order"] = [x for x in d["order"] if x != did]
        if d["active"] == did:
            d["active"] = DEFAULT
        self.save(d)
        shutil.rmtree(os.path.dirname(self.path(did, "x")), ignore_errors=True)
        return True, None

    def set_alias(self, did, name, alias):
        """The page draws this project's name as alias on that desktop; an empty alias (or None) removes it. The ids,
        links and everything sent to the server keep the real name."""
        if not isinstance(name, str) or not 0 < len(name) <= facets.ID_MAX:
            return False
        if alias in (None, ""):
            return self._edit(did, lambda _, r: r["aliases"].pop(name, None))
        a = _name(alias)

        def put(_, r):
            if name not in r["aliases"] and len(r["aliases"]) >= ALIASES_MAX:
                return False
            r["aliases"][name] = a
        return bool(a) and self._edit(did, put)

    def set_filter(self, did, filt):
        n = facets.normalize(filt)
        return n is not None and self._edit(did, lambda _, r: r.__setitem__("filter", n))

    def include(self, did, item, label=None):
        """An item sent to this desktop by shift-click: shown there even if the facets would hide it."""
        if not isinstance(item, str) or not 0 < len(item) <= facets.ID_MAX:
            return False

        def add(_, r):
            inc = r["filter"]["include"]
            if item not in inc:
                if len(inc) >= facets.INCLUDE_MAX:
                    return False
                inc.append(item)
            if isinstance(label, str) and label:
                r["labels"][item] = label[:LABEL_MAX]
        return self._edit(did, add)

    def exclude(self, did, item):
        def drop(_, r):
            r["filter"]["include"] = [i for i in r["filter"]["include"] if i != item]
            r["labels"].pop(item, None)
        return self._edit(did, drop)

    def set_tabs(self, did, tabs, active_tab, closed=None):
        """The desktop's open chat tabs (Q-079-STATE) — the ones the user opened by hand; the Coordinator's tab is always there
        and never listed, and the tabs that appear by themselves (CFG-1333, static/autotabs.js) are not listed either. With
        them the 'closed until' memory of those: {project: {"sid", "jobs"}}; None (a writer that sends none) leaves it."""
        if not isinstance(tabs, list) or len(tabs) > TABS_MAX or not all(isinstance(t, str) and 0 < len(t) <= TAB_MAX for t in tabs):
            return False
        if active_tab is not None and not isinstance(active_tab, str):
            return False
        mem = _closed(closed, True) if closed is not None else None
        if closed is not None and mem is None:
            return False

        def put(_, r):
            r.update(tabs=list(dict.fromkeys(tabs)), active_tab=active_tab)
            if mem is not None:
                r["closed"] = mem
        return self._edit(did, put)
