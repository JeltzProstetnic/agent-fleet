"""The user's corrections to his people (UN-033), kept in state/people.json:

    {"aliases": {"<from id>": "<into id>"}, "groups": {"<id>": "<group>"},
     "emails": {"<id>": ["addr", ...]}}

The DEV 2026-12-03: "<a misspelt name> and <the full name> are one person, merge", "<someone> is research". An alias
disappears into its target; a group override moves a person, and the importance follows the group.
CFG-1360: "emails" maps person ids to lists of email addresses added from the messages pane.
A missing or broken file is no corrections, never an error.
"""
import json
import re

from aos import overlay

SECTIONS = ("Researchers", "Colleagues", "Personal")   # contacts.md's sections, unless the overlay names its own
GROUPS = SECTIONS + ("WhatsApp",)


def people_sections():
    """contacts.md's people sections: the overlay's ("people_sections"), else SECTIONS."""
    s = overlay.get("people_sections", SECTIONS)
    return tuple(s) if isinstance(s, (list, tuple)) and all(isinstance(x, str) for x in s) else SECTIONS


def groups():
    """The people groups: contacts.md's sections, then WhatsApp."""
    return people_sections() + ("WhatsApp",)

_EMAIL_PATTERN = re.compile(r"^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$")


def _strings(d):
    return {k: v for k, v in d.items() if isinstance(k, str) and isinstance(v, str) and v} if isinstance(d, dict) else {}


def _email_lists(d):
    """Parse the emails dict: {str: [str, ...]} — only valid-looking addresses."""
    if not isinstance(d, dict):
        return {}
    out = {}
    for k, v in d.items():
        if not isinstance(k, str):
            continue
        addrs = [a for a in (v if isinstance(v, list) else []) if isinstance(a, str) and _EMAIL_PATTERN.match(a)]
        if addrs:
            out[k] = addrs
    return out


def load(path):
    try:
        with open(path, encoding="utf-8") as fh:
            d = json.load(fh)
    except (OSError, ValueError):
        d = None
    d = d if isinstance(d, dict) else {}
    return {"aliases": _strings(d.get("aliases")), "groups": _strings(d.get("groups")),
            "emails": _email_lists(d.get("emails"))}


def group_name(name):
    """A known group by its name or its first word, any case ("research" → "Researchers"); else None."""
    n = " ".join(name.split()).lower() if isinstance(name, str) else ""
    return next((g for g in groups() if n and n in (g.lower(), g.split()[0].lower())), None)


def live_aliases(aliases):
    """The aliases that apply: never onto itself, never onto someone who is folded away himself (a chain)."""
    return {a: b for a, b in aliases.items() if a != b and b not in aliases}


def fold(target, alias):
    """The target gains the alias's channels it lacks, the later last chat, the summed unread, the higher importance."""
    chats = [t for t in (target.get("last_chat"), alias.get("last_chat")) if t]
    return dict(target, channels={**(alias.get("channels") or {}), **(target.get("channels") or {})},
                last_chat=max(chats) if chats else None,
                unread=int(target.get("unread") or 0) + int(alias.get("unread") or 0),
                importance=max(target["importance"], alias["importance"]))


def apply(people, corr, importance):
    """people with the user's groups set, importance(person) computed, every alias folded into its target (input order).
    CFG-1360: emails from the corrections file are injected into channels.email."""
    groups, emails, out = corr.get("groups") or {}, corr.get("emails") or {}, []
    for p in people:
        q = dict(p, group=group_name(groups[p["id"]]) or groups[p["id"]]) if p["id"] in groups else dict(p)
        # CFG-1360: inject the first email from corrections into channels.email (if not already set)
        if q["id"] in emails and emails[q["id"]]:
            ch = dict(q.get("channels") or {})
            if not ch.get("email"):
                ch["email"] = emails[q["id"]][0]
            q = dict(q, channels=ch)
        out.append(dict(q, importance=importance(q)))
    by = {p["id"]: p for p in out}
    al = live_aliases({a: b for a, b in (corr.get("aliases") or {}).items() if a in by and b in by})
    for a in sorted(al):
        by[al[a]] = fold(by[al[a]], by[a])
    return [by[p["id"]] for p in out if p["id"] not in al]


def merge_error(aliases, known, a, b):
    """Why `a` cannot fold into `b`, or None: both known people, two of them, and no chain."""
    if not isinstance(a, str) or not isinstance(b, str) or a not in known or b not in known:
        return "unknown person"
    if a == b:
        return "a person cannot be merged into themselves"
    if b in aliases:
        return f"{b} is already merged into {aliases[b]}; merge into that one"
    if a in aliases.values():
        return f"others are merged into {a}; merge them into {b} directly"
    return None
