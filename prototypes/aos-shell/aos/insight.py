"""Onboarding insight (UN-038) and "what's next" (UN-041). Read-only; content is shown only after the user allows it."""
import datetime
import math
import os
import time

from .sources import meaningful, slug
from .weights import importance

PERSISTED = "Stays a file on this machine (and your private git backup). Nothing is uploaded."
PROCESSED = ("Read by the fleet's model only when you ask. Today that is Claude; the fleet can swap it for another "
             "provider or a local model.")


def summarize_markdown(text):
    lines = text.splitlines()
    return {"headings": [l.lstrip("#").strip() for l in lines if l.startswith("#")], "lines": len(lines)}


def insight_sources(defs, permissions):
    out = []
    for d in defs:
        exists = os.path.isfile(d["path"])
        s = {"id": d["id"], "label": d["label"], "path": d["path"], "exists": exists,
             "state": permissions.get(d["id"], "ask"), "persisted": PERSISTED, "processed": PROCESSED,
             "why": d.get("why", "")}
        if exists and s["state"] == "granted":
            with open(d["path"], encoding="utf-8", errors="replace") as fh:
                s["summary"] = summarize_markdown(fh.read())
        out.append(s)
    return out


def _days_until(due, now):
    try:
        d = datetime.date.fromisoformat(due)
    except (TypeError, ValueError):
        return None
    today = datetime.date.fromisoformat(time.strftime("%Y-%m-%d", time.localtime(now)))
    return (d - today).days


LIVE_ACTIONS = ("act", "present", "await-user-decision", "triage")


def whats_next(projects, pending, activity, answers, now, confidential, limit=14):
    prio = {p["name"]: p.get("priority") for p in projects}
    items = []
    for name, entries in pending.items():
        imp = importance(prio.get(name))
        for e in entries:
            if e.get("action") not in LIVE_ACTIONS or e.get("work", {}).get("status") == "done":
                continue
            days = _days_until(e.get("due"), now)
            if days is not None and days <= 0 and e.get("due_from") == "name":
                days = None  # a file cannot be created in the future: a past date in its name is its birthday (CFG-896)
            if days is None:
                fresh = 0.4 + 0.6 * math.exp(-float(e.get("age_days") or 0) / 21)
                score, source = 50 * imp * fresh, "handover"
            elif days <= 0:
                score, source = 100, "due today" if days == 0 else "overdue"
            elif days <= 3:
                score, source = 80, f"due in {days} d"
            elif days <= 14:
                score, source = 40 - days, f"due in {days} d"
            else:
                score, source = 5, f"scheduled {e['due']}"
            if e.get("action") == "await-user-decision":
                source += " · waits for your decision"
            title = e.get("work", {}).get("next") or e.get("title") or e.get("file")
            why = f"{source} — {e.get('file')}"
            if name in confidential:
                title, why = f"{name}: next step (confidential — open the project to see it)", source
            items.append({"id": slug(f"{name}-{e.get('file')}"), "title": title, "project": name,
                          "source": source, "why": why, "due": e.get("due"), "score": score})
    for name, events in activity.items():
        recent = [(ts, s) for ts, s in events if now - ts < 48 * 3600]
        if not recent:
            continue
        ts = max(t for t, _ in recent)
        subj = next((s for _, s in sorted(recent, reverse=True) if meaningful(s)), "")
        hours = int((now - ts) // 3600)
        title = f"Carry on with {name}" + ("" if name in confidential or not subj else f": {subj}")
        items.append({"id": slug(f"{name}-recent"), "title": title, "project": name, "source": "recent work",
                      "why": f"{len(recent)} changes in the last 48 h, last {hours} h ago", "due": None,
                      "score": 20 * importance(prio.get(name)) + min(len(recent), 20)})
    merged, conf_seen = [], {}
    for it in sorted(items, key=lambda i: -i["score"]):
        if it["project"] in confidential and it["source"] != "recent work":
            first = conf_seen.get(it["project"])
            if first:
                first["_n"] += 1
                first["title"] = f"{it['project']}: {first['_n']} open items (confidential — open the project to see them)"
                continue
            it["_n"] = 1
            conf_seen[it["project"]] = it
        merged.append(it)
    out = []
    for it in merged:
        it.pop("_n", None)
        ans = answers.get(it["id"])
        if ans == "no":
            continue
        it["answer"] = ans
        if ans == "later":
            it["score"] -= 1000
        elif ans == "yes":
            it["score"] += 1000
        out.append(it)
    out.sort(key=lambda i: -i["score"])
    return out[:limit]
