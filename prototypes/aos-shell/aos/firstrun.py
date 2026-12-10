"""The first run of AFOS (UN-091, CFG-1327 S2; docs/design/afos-alpha-scope-cfg1327.md §3, Q-1327-6 "UN-091 minimum").

A first install shows the chat only, with the DON'T PANIC art every time — afleet.sh's own first-run art, so both say the
same — and walks four steps before the full desk:
  coordinator  the Coordinator is not live: "Start the Coordinator" (fleet-session.sh start <config project>, after the
               minimal registry a fresh template lacks — minimal_registry); done for good once it was seen live, so a
               session ended later never sends the user back here;
  technical    the fleet's own onboarding (global/foundation/first-run-refinement.md) runs in that chat — only while
               <fleet>/.setup-pending says afleet has not done it yet; it moves on by itself once the Coordinator deletes it;
  read         "what may I read": only the sources that exist on this machine, and the probes of the hosts in ~/.ssh/config
               when there are any (Q-1327-16 — the Infrastructure panel probes them only after a yes);
  desk         a desk proposal (Q-1327-17: neutral defaults, People and Entertainment shown) and the priorities; its end
               writes state/onboarded, and the full desk follows.
The first two can be skipped (a fleet whose session will not start must not lock the user out of his desk). Pure: the
server (GET/POST /api/firstrun, /api/state's `firstrun`) reads the files and the sessions and hands the facts in."""
import json
import os
import re

STEPS = ("coordinator", "technical", "read", "desk")
SKIPPABLE = ("coordinator", "technical")
TITLES = {"coordinator": "Your Coordinator", "technical": "Setting up the fleet", "read": "What may I read",
          "desk": "Your desk and what comes first"}
# the widgets the desk proposal offers, in the desk's order (the chat is always there and never offered)
DESK_KEYS = ("projects", "next", "people", "topics", "entertainment")
DESK_LABELS = {"projects": "Projects", "next": "What's next", "people": "People", "topics": "Documents",
               "entertainment": "Entertainment"}

# afleet.sh's first-run art (its heredoc DONTPANIC), kept here for an installation without afleet.sh; the test keeps the two
# the same
DONT_PANIC = """\
 ██████╗   ██████╗  ███╗   ██╗ ████████╗
 ██╔══██╗ ██╔═══██╗ ████╗  ██║ ╚══██╔══╝
 ██║  ██║ ██║   ██║ ██╔██╗ ██║    ██║
 ██║  ██║ ██║   ██║ ██║╚██╗██║    ██║
 ██████╔╝ ╚██████╔╝ ██║ ╚████║    ██║
 ╚═════╝   ╚═════╝  ╚═╝  ╚═══╝    ╚═╝

 ██████╗  █████╗  ███╗   ██╗ ██╗  ██████╗
 ██╔══██╗██╔══██╗ ████╗  ██║ ██║ ██╔════╝
 ██████╔╝███████║ ██╔██╗ ██║ ██║ ██║
 ██╔═══╝ ██╔══██║ ██║╚██╗██║ ██║ ██║
 ██║     ██║  ██║ ██║ ╚████║ ██║ ╚██████╗
 ╚═╝     ╚═╝  ╚═╝ ╚═╝  ╚═══╝ ╚═╝  ╚═════╝

 Starting Agent Fleet."""
_HEREDOC = re.compile(r"<< 'DONTPANIC'\n(.*?)\nDONTPANIC\n", re.S)


def art(fleet_root):
    """The DON'T PANIC art as afleet.sh shows it on its first run; the copy above when afleet.sh is not there."""
    try:
        with open(os.path.join(fleet_root, "setup", "scripts", "afleet.sh"), encoding="utf-8") as fh:
            m = _HEREDOC.search(fh.read())
    except OSError:
        return DONT_PANIC
    return m.group(1).strip("\n") if m else DONT_PANIC


def minimal_registry(name, path, machine):
    """The registry afleet-lib.sh's parse_registry writes when it finds none: the config project only. A fresh template has
    no registry.md until af runs, and fleet-session.sh start resolves the project from it."""
    return ("# Project Registry\n\n## Projects\n\n"
            "| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
            "|---------|----------|--------|------|--------------|----------|------|-------|-------|\n"
            f"| {name} | P1 | — | `{path}` | | {machine} | meta | active | Auto-created by AFOS's first run |\n")


def load(path):
    """The steps done or skipped so far, {step: "done" | "skipped"}; an unreadable file is a fresh start."""
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return {}
    return {k: v for k, v in data.items() if k in STEPS and v in ("done", "skipped")} if isinstance(data, dict) else {}


def mark(path, step, how):
    """Record a step as done or skipped; the whole progress back."""
    if step not in STEPS or how not in ("done", "skipped"):
        raise ValueError(f"not a first-run step: {step!r} {how!r}")
    data = dict(load(path), **{step: how})
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(data, fh, indent=1, sort_keys=True)
    os.replace(tmp, path)
    return data


def step_now(onboarded, progress, live, setup_pending):
    """The step to show, or None when there is no first run (onboarded, or every step behind)."""
    if onboarded:
        return None
    for s in STEPS:
        if progress.get(s):
            continue
        if s == "coordinator" and live:
            continue
        if s == "technical" and not setup_pending:
            continue
        return s
    return None


def read_sources(insight, hosts, permissions):
    """What "what may I read" offers: the insight sources that exist here, then the hosts' probes when ~/.ssh/config has
    any. A source's state is the user's answer so far (ask | granted | declined); for the probes S1's "allowed" is a yes too."""
    out = [s for s in insight if s.get("exists")]
    if hosts:
        names = [h[0] for h in hosts]
        shown = ", ".join(names[:6]) + (f" and {len(names) - 6} more" if len(names) > 6 else "")
        state = permissions.get("probes", "ask") if isinstance(permissions, dict) else "ask"
        out.append({"id": "probes", "label": "Your machines", "path": "~/.ssh/config", "exists": True,
                    "state": "granted" if state in ("granted", "allowed") else state if state in ("declined", "ask") else "ask",
                    "why": f"may the Infrastructure panel check that they answer: {shown}",
                    "persisted": "Only whether each one answered, on this machine.",
                    "processed": "A connection to each host's ssh port; nothing is logged in to, nothing is read there."})
    return out


def _n(count, one, many):
    return f"{count} {one if count == 1 else many}"


def desk_proposal(counts):
    """The desk's widgets as a proposal, every one ticked (Q-1327-17), each with what it would show today."""
    c = {k: int(counts.get(k) or 0) for k in DESK_KEYS}
    notes = {
        "projects": f"{_n(c['projects'], 'project', 'projects')} in your registry" if c["projects"]
        else "your projects, once the registry lists any",
        "next": f"{_n(c['next'], 'open item', 'open items')} your projects left for you" if c["next"]
        else "what your projects leave open for you — empty until they leave something",
        "people": f"{_n(c['people'], 'person', 'people')} from your contacts" if c["people"]
        else "your people, once you add contacts",
        "topics": "your recent files and your document catalog",
        "entertainment": "YouTube and music",
    }
    return [{"key": k, "label": DESK_LABELS[k], "note": notes[k], "on": True} for k in DESK_KEYS]


def view(step, progress=None, live=False, setup_pending=False, art="", coordinator="", sources=(), desk=()):
    """What the page draws: {"active": False} without a first run, else the step, every step's state, the art, the
    Coordinator, the technical part's state, the sources and the desk proposal."""
    if step is None:
        return {"active": False}
    progress = progress or {}
    at = STEPS.index(step)
    steps = [{"id": s, "title": TITLES[s],
              "state": "now" if i == at else "next" if i > at else "skipped" if progress.get(s) == "skipped" else "done"}
             for i, s in enumerate(STEPS)]
    technical = ("skipped" if progress.get("technical") == "skipped" else "pending") if setup_pending else "done"
    return {"active": True, "step": step, "steps": steps, "art": art, "coordinator": coordinator, "live": bool(live),
            "technical": technical, "sources": list(sources), "desk": list(desk)}
