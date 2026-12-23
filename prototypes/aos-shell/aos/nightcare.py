"""Care, loop, AFK and DND as AFOS shows them (CFG-1259, UN-111: the DEV "make this whole care loop afk dnd stuff intuitive on
the afos UI ASAP"), the usage it shows (CFG-1269, UN-118: the CRI ring, the weekly window, the long-running tasks in place of
"Now:"), and the whole-message lines its controls type.

Read-only on the fleet's own state, in the fleet's own formats — nothing here writes a fleet file or types a key (the automatic
cls's flag and care's default file are aos/autocls.py's, CFG-1242 S2):
  ~/.afd-care            one line (lib-care.sh care_read): state epoch owner project sid threshold [scope…]
  ~/.afd-afk, ~/.afd-dnd flag files holding their switch time (the afd CLI; lib-dnd.sh dnd_paths)
  ~/.afd-loop.d/<pid>    key=value per looping session, keyed by the claude pid (lib-loop.sh loop_read)
  ~/.claude/.context-budget-<sid>.json   the statusline's sidecar {pct, used_k, size, …} (statusline-command.sh)
  ~/.local/state/cswap-fleet/status.json the accounts' weekly windows (cswap-poll.sh); never an e-mail address leaves here
  ~/.claude/.gpi-state.json              GPI's jobs (gpi.sh); a service is not a job (CFG-1100)
  <project>/{docs/pending-*.md, next-session-task.md, session-context.md}  `## Parked decisions` (lib-dnd.sh dnd_end_check)
  ~/.afd-loop.d/parked-answered/<ID>   "<epoch> <project>" + the answer: a parked decision the user answered (CFG-1430,
                                       parked-answer-record.sh) — no longer counted here, as lib-parked.sh no longer asks it
Paths follow the HOME given (tests: a temp dir) and the fleet's own knobs (CARE_FILE, CARE_AFK_FILE, LOOP_STATE_DIR,
LOOP_STATUS_FILE, CONTEXT_BUDGET_DIR, GPI_STATE). The lines are the fleet's quick commands (global/CLAUDE.md):
`dnd` / `dnd off`, `care [projects] [50-90]` / `care off`, `loop [N] [HH:MM] [PRJ-NN…]` / `loop off` — each typed as the
WHOLE message, so the prompt hook of the session that gets it acts on it.
"""
import glob
import json
import os
import re
import time
import urllib.parse
import urllib.request

from . import infra, outbound

# the context bar's four bands (CRI, CFG-1242, Q-1242-CRI): statusline-command.sh ctx_colour
_CRI = ((80, "red"), (60, "orange"), (50, "yellow"), (0, "green"))
LEASE_RESOURCE = infra.DEFAULT_RESOURCE   # read_leases' default; the server names this machine's card (CFG-1712)
_SID = re.compile(r"^[A-Za-z0-9_-]{1,80}$")
_ITEM = re.compile(r"^[A-Za-z]{2,8}-\d{1,5}$")          # lib-loop-match.sh: a backlog id
_TIME = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")         # HH:MM, 00:00-23:59
_WORD = re.compile(r"^[A-Za-z0-9._-]{1,60}$")            # a registry project name, as care's words take it
_PARKED = re.compile(r"^(#{2,6})\s+Parked decisions\b", re.I)
_HEAD = re.compile(r"^(#{1,6})\s")
# an item's stable ID: its first word when it is `Q-` plus the WHOLE token — letters, digits, hyphens, case as written — as
# the handovers write them (Q-1430-RULE, Q-PC-COMPUTE, Q-alpha-3; CFG-1430: Q-1430-RULE is neither Q-1430 nor Q-1430-RULE2)
_ID = re.compile(r"^[\W_]*?(Q-[A-Za-z0-9-]*[A-Za-z0-9])[*`_\s]*[:—–-]?\s*(.*)$")
_NONE = re.compile(r"^\(?\s*(none|nothing|n/a|—|-)\s*\)?\.?$", re.I)
_STRUCK = re.compile(r"^[\s*_`]*~~")   # an item struck through (`~~…~~`, also inside **bold**): settled, moot (CFG-1329)
_ID_FILE = re.compile(r"^Q-[A-Za-z0-9-]*[A-Za-z0-9]$")   # a record file's name (CFG-1430): an ID and nothing else
_REC = re.compile(r"^(\d+)\s+(\S*)")                           # its first line: "<epoch> <project>"
# a pending file's own state (session-protocol.md): `<!-- Action: reference -->` (or the bare `Action: reference`) and a Work
# block with `status=done` mean its decisions were settled or demoted — not open decisions (CFG-1329)
_ACTION_REF = re.compile(r"^(?:<!--\s*)?Action:\s*reference\b", re.I | re.M)
_WORK_DONE = re.compile(r"<!--\s*Work:[^>]*\bstatus\s*=\s*done\b", re.I)
HEAD_LINES = 12   # the header lines a pending file's state is read from
ITEMS_MAX = 12


def paths(home, env=None):
    env = env or {}
    h = lambda *p: os.path.join(home, *p)   # noqa: E731
    loops = env.get("LOOP_STATE_DIR") or h(".afd-loop.d")
    return {"care": env.get("CARE_FILE") or h(".afd-care"), "afk": env.get("CARE_AFK_FILE") or h(".afd-afk"),
            "dnd": h(".afd-dnd"), "loops": loops, "answered": os.path.join(loops, "parked-answered"),
            "sidecars": env.get("CONTEXT_BUDGET_DIR") or h(".claude"),
            "cswap": env.get("LOOP_STATUS_FILE") or h(".local", "state", "cswap-fleet", "status.json"),
            "gpi": env.get("GPI_STATE") or h(".claude", ".gpi-state.json"), "afd_env": h(".afd-env"),
            # the shutdown-follow hooks' state dir (CFG-1451, aos/ending.py): driver markers and watcher records
            "follow": env.get("SHUTDOWN_FOLLOW_DIR") or h(".local", "state", "shutdown-follow")}


def _first_line(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.readline().strip()
    except OSError:
        return None


def read_json(path):
    return _json(path)


def _json(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return None


def read_flag(path):
    """AFK or DND: the flag file exists while it is on and holds its switch time."""
    if not os.path.exists(path):
        return {"on": False, "since": None}
    return {"on": True, "since": (_first_line(path) or "")[:40] or None}


def read_care(path):
    """~/.afd-care as lib-care.sh care_read reads it; None = off (no file, or a malformed line)."""
    p = (_first_line(path) or "").split()
    if len(p) < 6 or p[0] not in ("armed", "active") or not p[1].isdigit() or not p[5].isdigit():
        return None
    if not (p[2].isdigit() or p[2] == "-"):
        return None
    return {"state": p[0], "since": int(p[1]), "owner": int(p[2]) if p[2].isdigit() else None, "project": p[3],
            "threshold": int(p[5]), "scope": p[6:]}


def covers(care, project, path=None):
    """Whether an active care shift watches this session: its scope (session labels — the project dir's basename, as
    remote-session.sh resolves them — none = every live session), and never the caretaker's own session."""
    if not care or care.get("state") != "active" or project == care.get("project"):
        return False
    scope = care.get("scope") or []
    return not scope or project in scope or bool(path and os.path.basename(path.rstrip("/")) in scope)


def read_loop(d, pid):
    """~/.afd-loop.d/<claude pid> (lib-loop.sh loop_read): None when there is none, or no state line."""
    if not str(pid).isdigit():
        return None
    kv = {}
    try:
        with open(os.path.join(d, str(pid)), encoding="utf-8", errors="replace") as fh:
            for line in fh:
                k, sep, v = line.rstrip("\n").partition("=")
                if sep:
                    kv[k.strip()] = v.strip()
    except OSError:
        return None
    if kv.get("state") not in ("active", "ended"):
        return None
    num = lambda k: int(kv[k]) if kv.get(k, "").isdigit() else None   # noqa: E731 — "-" or missing = none
    items = [i for i in kv.get("items", "-").split() if i != "-"]
    return {"state": kv["state"], "round": num("round"), "restarts": num("restarts") or 0, "max": num("max"),
            "until": num("until"), "items": items, "work": kv.get("work") or None, "project": kv.get("project") or None,
            "cwd": kv.get("cwd") or None, "reason": None if kv.get("reason") in (None, "", "-") else kv["reason"]}


def items_state(items, backlog_text):
    """'CFG-1 [x], CFG-2 [ ]' — each item's box in the backlog (lib-loop-match.sh loop_items_state)."""
    out = []
    for i in items:
        m = re.search(rf"^\s*- \[([ x?>])\] .*\b{re.escape(i)}\b", backlog_text or "", re.M)
        out.append(f"{i} [{m.group(1) if m else '?'}]")
    return ", ".join(out)


def _hhmm(epoch):
    return time.strftime("%H:%M", time.localtime(epoch))


def loop_view(lp):
    """What a tab's ↻ says on hover (lib-loop.sh _loop_left_text): the round, restarts left, the time, the items' state."""
    if not lp:
        return None
    if lp["state"] != "active":
        return {"on": False, "state": lp["state"], "until": None, "items": lp["items"],
                "left": f"loop ended: {lp['reason'] or 'stopped'}"}
    parts = ["restarts unlimited" if lp["max"] is None else f"{lp['max'] - lp['restarts']} restart(s) left of {lp['max']}"]
    until = _hhmm(lp["until"]) if lp["until"] else None
    if until:
        parts.append(f"until {until}")
    if lp["items"]:
        backlog = ""
        if lp.get("cwd"):
            try:
                with open(os.path.join(lp["cwd"], "backlog.md"), encoding="utf-8", errors="replace") as fh:
                    backlog = fh.read()
            except OSError:
                pass
        parts.append("items: " + items_state(lp["items"], backlog))
    left = "; ".join(parts)
    if lp["max"] is None and not until and not lp["items"]:
        left += " — until no work is left"
    return {"on": True, "state": "active", "until": until, "items": lp["items"],
            "left": (f"round {lp['round']} · " if lp["round"] else "") + left}


def cri(pct):
    return next(b for lo, b in _CRI if (pct or 0) >= lo)


def read_sidecar(d, sid):
    """The statusline's per-session context sidecar: {pct, used_k, size}, or None."""
    if not sid or not _SID.match(str(sid)):
        return None
    j = _json(os.path.join(d, f".context-budget-{sid}.json"))
    if not isinstance(j, dict) or not isinstance(j.get("pct"), int):
        return None
    return {"pct": j["pct"], "used_k": j.get("used_k") if isinstance(j.get("used_k"), int) else None,
            "size": j.get("size") if isinstance(j.get("size"), int) else None}


def ring(listed_pct, sidecar):
    """A tab's context ring (CFG-1269): the sidecar when there is one (the statusline writes it on every refresh), else
    the session list's figure."""
    pct = sidecar["pct"] if sidecar else int(listed_pct or 0)
    return {"pct": pct, "band": cri(pct), "used_k": sidecar and sidecar["used_k"], "size": sidecar and sidecar["size"]}


def _int(v):
    return int(round(v)) if isinstance(v, (int, float)) else None


def accounts(status):
    """Every account's weekly window — and its 5-hour window when it has one (CFG-1291) — from cswap's status.json, the
    active one first; alias, plan and figures only."""
    out = []
    for a in (status or {}).get("accounts", []) if isinstance(status, dict) else []:
        sd = ((a.get("usage") or {}).get("sevenDay") or {}) if isinstance(a, dict) else {}
        fh = ((a.get("usage") or {}).get("fiveHour") or None) if isinstance(a, dict) else None   # CFG-1291: Max has one
        out.append({"alias": a.get("alias") or str(a.get("number", "?")), "active": bool(a.get("active")),
                    "plan": (a.get("plan") or {}).get("label") if isinstance(a.get("plan"), dict) else None,
                    "pct": _int(sd.get("pct")), "clock": sd.get("clock"), "countdown": sd.get("countdown"),
                    "expected": _int(sd.get("expectedPct")),
                    "ahead": sd.get("aheadOfPace") if isinstance(sd.get("aheadOfPace"), bool) else None,
                    "five": {"pct": _int(fh.get("pct")), "clock": fh.get("clock"), "countdown": fh.get("countdown")}
                    if isinstance(fh, dict) else None})
    return sorted(out, key=lambda x: not x["active"])


def weekly(status):
    return next((a for a in accounts(status) if a["active"]), None)


def gpi_entries(state, now, live=None):
    """GPI's jobs as the console's statusline shows them, each with its op — whose tmux session and log say which project's
    tab it belongs in and how it ended (CFG-1270): no service (CFG-1100), none finished over 60 s ago, none whose tmux
    session is gone (10 s grace after the start; live None = not checked). The statusline's rank: a running job before a
    finished one (CFG-1659), then progress, then the oldest. [(job, op)]."""
    ops = (state or {}).get("ops") if isinstance(state, dict) else None
    out = []
    for o in (ops or {}).values():
        if not isinstance(o, dict) or o.get("kind") == "service":
            continue
        done, ts = o.get("completed_at"), o.get("tmux_session")
        if done and now - done > 60:
            continue
        if not done and ts and live is not None and ts not in live and now - (o.get("started") or now) > 10:
            continue
        si, st = o.get("seq_index"), o.get("seq_total")
        out.append((-(o.get("pct") or 0), o.get("started") or 0, {
            "kind": "job", "label": str(o.get("label") or "?")[:80], "pct": o.get("pct") if isinstance(o.get("pct"), int) else None,
            "detail": str(o["detail"])[:40] if o.get("detail") else None, "seq": f"{si}/{st}" if si and st else None, "done": bool(done)}, o))
    return [(j, o) for _, _, j, o in sorted(out, key=lambda x: (x[2]["done"], x[0], x[1]))]


def gpi_jobs(state, now, live=None):
    """The top line's jobs (UN-118): gpi_entries without their ops."""
    return [j for j, _ in gpi_entries(state, now, live)]


def tmux_sessions(run=None):
    """Live tmux session names, as the statusline asks (_gpi_tmux_sessions): no server = none alive; any other failure
    proves nothing (None)."""
    import subprocess
    try:
        r = (run or subprocess.run)(["tmux", "list-sessions", "-F", "#{session_name}"], capture_output=True, text=True, timeout=2)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if r.returncode == 0:
        return set(r.stdout.split("\n"))
    return set() if ("no server running" in r.stderr or "No such file or directory" in r.stderr) else None


def lease_tasks(raw):
    """The card's leases (AFD's /api/resources answer): who holds what for how long, who waits — never a lease secret."""
    s = infra.lease_summary(raw)
    if not s:
        return []
    unit = s["unit"]
    return [{"kind": "lease", "project": a["project"], "job": a["job"], "amount": a["amount"], "unit": unit,
             "minutes": a["minutes"], "queued": None} for a in s["active"]] + \
        [{"kind": "lease", "project": q["project"], "job": q["job"], "amount": q["amount"], "unit": unit,
          "minutes": None, "queued": q["position"]} for q in s["queue"]]


def all_lease_tasks(raws):
    """Every card's leases as jobs (CFG-1679: Jobs read only gpu:wsl-4090, so the Z8's cards' leases never showed — the user 2026-12-22
    13:45): {resource: AFD's answer or None} → lease_tasks of each, in the order given, each named with its "resource"."""
    return [dict(t, resource=res) for res, raw in (raws or {}).items() for t in lease_tasks(raw)]


def read_leases(afd_env_path, env=None, resource=LEASE_RESOURCE, timeout=4):
    """AFD's answer for the card, with the URL and token from that HOME's .afd-env (env only fills what it lacks, and
    only when given: tests pass none). None when there is no AFD to ask or it does not answer."""
    cfg = {}
    try:
        with open(afd_env_path, encoding="utf-8") as fh:
            for line in fh:
                k, _, v = line.strip().partition("=")
                cfg[k] = v.strip()
    except OSError:
        pass
    for k in ("AFD_URL", "AFD_TOKEN"):
        if not cfg.get(k) and env and env.get(k):
            cfg[k] = env[k]
    if not cfg.get("AFD_URL") or not cfg.get("AFD_TOKEN"):
        return None
    url = cfg["AFD_URL"].rstrip("/") + "/api/resources/" + urllib.parse.quote(resource, safe="")
    req = urllib.request.Request(url, headers=outbound.headers({"Authorization": "Bearer " + cfg["AFD_TOKEN"]}))   # CFG-1343
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read())
    except (OSError, ValueError):
        return None


def parked(text):
    """The decisions under a `## Parked decisions` heading (any level from ##, as lib-dnd.sh finds it): one per top-level
    bullet or sub-heading, continuation lines joined, until a heading of the same level or higher. [{"id", "text"}]."""
    out, level, cur = [], None, None
    for line in (text or "").splitlines():
        m, h = _PARKED.match(line), _HEAD.match(line)
        if level is None:
            if m:
                level = len(m.group(1))
            continue
        if h and len(h.group(1)) <= level:
            break
        if h or re.match(r"^[-*+] ", line):
            cur = [line[len(h.group(0)):] if h else line[2:]]
            out.append(cur)
        elif cur is not None and line.strip():
            cur.append(line.strip())
    res = []
    for parts in out:
        whole = " ".join(p.strip() for p in parts if p.strip())
        if not whole or _NONE.match(whole) or _STRUCK.match(whole):   # struck through = settled (CFG-1329)
            continue
        m = _ID.match(whole)
        res.append({"id": m.group(1), "text": m.group(2).strip()[:300]} if m else {"id": None, "text": whole[:300]})
    return res


def settled(text):
    """True for a pending file whose header says its decisions are no longer open: `Action: reference` or a Work block with
    `status=done` (CFG-1329: AFOS listed two parked decisions from a file already reference/done)."""
    head = "\n".join((text or "").splitlines()[:HEAD_LINES])
    return bool(_ACTION_REF.search(head) or _WORK_DONE.search(head))


def answered_ids(d):
    """The parked decisions the user answered (CFG-1430): one file per ID under <loops>/parked-answered/, as the PostToolUse
    hook parked-answer-record.sh writes it — "<epoch> <project>" then the answer. {id: {"at", "project", "answer"}}; a file
    whose name is not an ID, or whose first line is not "<epoch> <project>", is ignored."""
    out = {}
    try:
        names = os.listdir(d)
    except OSError:
        return out
    for n in names:
        if not _ID_FILE.match(n):
            continue
        try:
            with open(os.path.join(d, n), encoding="utf-8", errors="replace") as fh:
                first, answer = fh.readline(), fh.readline()
        except OSError:
            continue
        m = _REC.match(first)
        if m:
            out[n] = {"at": int(m.group(1)), "project": m.group(2), "answer": answer.strip()[:300]}
    return out


def parked_in(project_dir, answered=None):
    """A project's parked decisions, from the files DND's end reads them in; each one once (by id, else by its words).
    A settled file (reference / done) is skipped, so is a struck-through item (`parked`), and so is one the user answered
    (`answered`, answered_ids: a record for this project — the directory's basename, as the hook names it — or for none)."""
    if not project_dir or not os.path.isdir(project_dir):
        return []
    files = sorted(glob.glob(os.path.join(project_dir, "docs", "pending-*.md"))) + \
        [os.path.join(project_dir, f) for f in ("next-session-task.md", "session-context.md")]
    proj = os.path.basename(project_dir.rstrip("/"))
    out, seen = [], set()
    for f in files:
        try:
            with open(f, encoding="utf-8", errors="replace") as fh:
                text = fh.read(200_000)
        except OSError:
            continue
        if settled(text):
            continue
        for d in parked(text):
            a = (answered or {}).get(d["id"]) if d["id"] else None
            if a and a["project"] in ("", proj):
                continue
            key = d["id"] or d["text"]
            if key not in seen:
                seen.add(key)
                out.append(d)
    return out


# ---- the lines AFOS types (each the whole message, so the receiving session's prompt hook acts on it) ----
def loop_line(body):
    """(line, None) or (None, why) for a tab's ↻▾: on = until no work, count = N restarts, until = a time, items = until
    those backlog items are done, off."""
    body = body if isinstance(body, dict) else {}
    mode = body.get("mode")
    if mode == "on":
        return "loop", None
    if mode == "off":
        return "loop off", None
    if mode == "count":
        n = body.get("n")
        n = int(n) if isinstance(n, int) or (isinstance(n, str) and n.isdigit()) else None
        return (f"loop {n}", None) if n and 1 <= n <= 99 else (None, "a restart count from 1 to 99")
    if mode == "until":
        at = body.get("at")
        return (f"loop {at}", None) if isinstance(at, str) and _TIME.match(at) else (None, "a time as HH:MM, 00:00 to 23:59")
    if mode == "items":
        items = body.get("items")
        if not isinstance(items, list) or not items or len(items) > ITEMS_MAX \
                or not all(isinstance(i, str) and _ITEM.match(i.strip()) for i in items):
            return None, f"1 to {ITEMS_MAX} backlog items like CFG-1259"
        ids = list(dict.fromkeys(i.strip().upper() for i in items))
        return "loop " + " ".join(ids), None
    return None, "unknown loop mode (on, count, until, items, off)"


def care_line(on, projects=(), threshold=None, live=()):
    """`care off`, or `care [projects] [50-90]`: the scope among the live sessions (none = every live session), the restart
    limit (empty = the machine's default; 50 since CFG-1458)."""
    if not on:
        return "care off", None
    if not isinstance(projects, (list, tuple)) or not all(isinstance(p, str) and _WORD.match(p) and p in live for p in projects):
        return None, "the scope names a session that is not running"
    if threshold in (None, ""):
        t = None
    elif isinstance(threshold, int) or (isinstance(threshold, str) and threshold.isdigit()):
        t = int(threshold)
        if not 50 <= t <= 90:
            return None, "a restart limit from 50 to 90 %"
    else:
        return None, "a restart limit from 50 to 90 %"
    return " ".join(["care", *dict.fromkeys(projects), *([str(t)] if t else [])]), None


def night_lines(op, on=None):
    """The moon (Q-AFOS-NIGHT): good night = DND (AFK comes with it, lib-dnd.sh) + care for every live session; good
    morning = both off (DND's end restores AFK as it was). The ▾'s DND switch alone."""
    if op == "on":
        return ["dnd", "care"]
    if op == "off":
        return ["dnd off", "care off"]
    if op == "dnd":
        return ["dnd" if on else "dnd off"]
    return None


def user_name(profile_text):
    """The user's first name from the fleet's user profile (global/foundation/user-profile.md: "# User Profile — Anna
    Muster", else its first bold name)."""
    m = re.search(r"^#\s*User Profile\s*[—–-]\s*(\S.*)$", profile_text or "", re.M) or \
        re.search(r"^\*\*([^*\n]{2,60})\*\*", profile_text or "", re.M)
    return m.group(1).split()[0] if m else None
