"""The task board tab (UN-071): every project's backlog as Backlog / Selected / In progress / Review / Done.

Read from each project's `backlog.md` (the fleet's backlog convention): `[ ]` open — Selected when it is P0/P1 (the DEV:
"prioritized todo = selected"), Backlog otherwise; `[>]` in progress; `[?]` awaiting verification = Review; `[x]` done.
A confidential project's items never leave it: it is named, its cards are not read.
"""
import os
import re

LINE = re.compile(r"^\s*- \[([ >?x])\] (?:\[(P\d)\] )?`([A-Za-z0-9][\w.-]*-\d+)`\s*(.*)$")
STATES = {" ": "backlog", ">": "progress", "?": "review", "x": "done"}
DONE_CAP = 15


def _title(rest):
    m = re.search(r"\*\*(.+?)\*\*", rest)
    t = m.group(1) if m else re.sub(r"^(\([^)]*\)\s*)+", "", rest)
    return t.rstrip(":").strip()[:140]


def parse_backlog(text):
    out = []
    for line in (text or "").splitlines():
        m = LINE.match(line)
        if not m:
            continue
        mark, prio, ident, rest = m.groups()
        state = STATES[mark]
        if state == "backlog" and prio in ("P0", "P1"):
            state = "selected"
        out.append({"id": ident, "state": state, "prio": prio or "", "title": _title(rest)})
    return out


def read_board(projects, confidential, project=None):
    cards, names, closed = [], [], []
    for p in projects:
        if project and p["name"] != project:
            continue
        path = os.path.join(p.get("path") or "", "backlog.md")
        if not p.get("path") or not os.path.isfile(path):
            continue
        if p["name"] in confidential:
            closed.append(p["name"])
            continue
        with open(path, encoding="utf-8", errors="replace") as fh:
            items = parse_backlog(fh.read())
        done = 0
        for c in items:
            if c["state"] == "done":
                done += 1
                if done > DONE_CAP:
                    continue
            cards.append(dict(c, project=p["name"]))
        names.append(p["name"])
    return {"cards": cards, "projects": names, "confidential": closed}
