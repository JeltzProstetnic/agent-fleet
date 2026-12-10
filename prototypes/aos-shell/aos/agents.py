"""A session's background work as its chat window shows it (CFG-1270, UN-118: the DEV "the background agents are not visible
from the chat window"; Q-PRIO-1269-1271: a session's subagents and its tmux jobs).

Read-only, in the formats Claude Code and the fleet write them (measured on WSL 2026-12-04):
  <config>/projects/<cwd>/<sid>/subagents/agent-<id>.meta.json  {agentType, description, toolUseId[, parentAgentId]}
  <config>/projects/<cwd>/<sid>/subagents/agent-<id>.jsonl      the agent's own transcript: its first entry is its start,
       its last write (mtime) its latest activity, its last tool call what it does now
  <config>/projects/<cwd>/<sid>.jsonl   the session's: the Agent call (type and label where a meta is missing — 1 of 242 here),
       its async_launched result (agentId, model) and the <task-notification> that ends it: completed, failed or killed. A
       nested agent's notice lands in its parent agent's transcript. "Completed" can be interim (the agent still waits on
       background work of its own): an agent that writes again after its notice is working again.
  GPI's ops (nightcare.gpi_entries, the top line's reader) → the tmux session each runs in → its AFLEET_PROJECT (tmux-launch.sh
       pins the caller's, CFG-1007), else its start directory; a finished job's log ends `EXIT_CODE: <rc>`.
What this cannot tell: an agent started before a /clear runs on in the process but writes beside the OLD transcript, so the
new one does not list it; a foreground Agent call ends with its tool result, not a notice (taken when it has an agentId and a
status — none measured: all ~1,000 agents here ran in the background); a job not started through tmux-launch.sh has no GPI op.
"""
import datetime
import json
import os
import re
import subprocess
import threading

from . import transcript

FINISHED_SHOWN = 1800      # s: a finished agent or job stays in its tab this long, dimmed
GRACE = 10                 # s: a write this close to its notice is the same turn, not new work
STEP_TAIL = 65536          # bytes of an agent's transcript read for its latest step
READ_BLOCK = 1 << 22       # a transcript is read in blocks of 4 MB, never whole
_AGENT_FILE = re.compile(r"^agent-([A-Za-z0-9_-]{1,64})\.(?:meta\.json|jsonl)$")
_TID, _TUID, _STATUS, _MS = (re.compile(rf"<{t}>([^<]{{1,200}})</{t}>") for t in ("task-id", "tool-use-id", "status", "duration_ms"))
_EXIT = re.compile(r"^EXIT_CODE: (\d+)\s*$", re.M)
_ENDED = {"completed": "done", "failed": "failed", "killed": "stopped"}


def _epoch(ts):
    try:
        return datetime.datetime.fromisoformat(str(ts).replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def _json(path):
    try:
        with open(path, encoding="utf-8") as fh:
            j = json.load(fh)
        return j if isinstance(j, dict) else None
    except (OSError, ValueError):
        return None


class Notices:
    """What transcripts say about their agents — the calls, the launches, the ends — read once, then only what was appended
    (a session's transcript grows to tens of MB). Also each agent's first timestamp and latest step, cached."""

    def __init__(self):
        self._files, self._first, self._steps, self._lock = {}, {}, {}, threading.Lock()

    def position(self, path):
        return self._files.get(path, {}).get("pos", 0)

    def scan(self, path):
        with self._lock:
            try:
                st = os.stat(path)
            except OSError:
                return {"ended": {}, "calls": {}, "agents": {}}
            f = self._files.get(path)
            if f is None or st.st_size < f["pos"] or st.st_ino != f["ino"]:   # new, or rewritten: from the start
                f = self._files[path] = {"pos": 0, "ino": st.st_ino, "rest": b"", "ended": {}, "calls": {}, "agents": {}}
            if st.st_size > f["pos"]:
                with open(path, "rb") as fh:
                    fh.seek(f["pos"])
                    while block := fh.read(READ_BLOCK):
                        lines = (f["rest"] + block).split(b"\n")
                        f["rest"] = lines.pop()   # a line Claude Code is still writing waits for the next scan
                        for raw in lines:
                            _take(f, raw)
                    f["pos"] = fh.tell()
            return f

    def first(self, path):
        """An agent's start: the timestamp of the first entry of its own transcript (never changes)."""
        if path not in self._first:
            try:
                with open(path, encoding="utf-8", errors="replace") as fh:
                    self._first[path] = _epoch((json.loads(fh.readline()) or {}).get("timestamp"))
            except (OSError, ValueError, AttributeError):
                return None
        return self._first[path]

    def step(self, path, size):
        hit = self._steps.get(path)
        if not hit or hit[0] != size:
            hit = self._steps[path] = (size, _step(path, size))
        return hit[1]


def _take(f, raw):
    """One transcript line: a notice that an agent ended, an Agent call, or its launch result."""
    if b"<task-id>" in raw:
        _take_notices(f, raw)
    if (b'"tool_use"' in raw and (b'"Agent"' in raw or b'"Task"' in raw)) or b'"agentId"' in raw and b'"tool_result"' in raw:
        _take_call(f, raw)


def _take_notices(f, raw):
    """Every <task-notification> in the line — a user entry, a queue-operation, or one quoted in another entry: its task
    (= the agent's id), status, duration; the line's own timestamp is when it arrived. The last one for an id wins."""
    text = raw.decode("utf-8", "replace")
    try:
        ts = _epoch(json.loads(text).get("timestamp"))
    except (ValueError, AttributeError):
        ts = None
    for chunk in text.split("<task-notification>")[1:]:
        chunk = chunk.split("</task-notification>")[0]
        tid, st = _TID.search(chunk), _STATUS.search(chunk)
        if tid and st:
            ms, tu = _MS.search(chunk), _TUID.search(chunk)
            f["ended"][tid.group(1)] = {"status": st.group(1), "ts": ts, "ms": int(ms.group(1)) if ms and ms.group(1).isdigit() else None,
                                        "tool": tu.group(1) if tu else None}


def _take_call(f, raw):
    try:
        e = json.loads(raw)
    except ValueError:
        return
    ts, content = _epoch(e.get("timestamp")), (e.get("message") or {}).get("content")
    for b in content if isinstance(content, list) else []:
        if not isinstance(b, dict):
            continue
        if b.get("type") == "tool_use" and b.get("name") in ("Agent", "Task"):
            inp = b.get("input") if isinstance(b.get("input"), dict) else {}
            f["calls"].setdefault(b.get("id"), {}).update(type=inp.get("subagent_type") or "general-purpose", label=inp.get("description"), ts=ts)
        elif b.get("type") == "tool_result" and isinstance(e.get("toolUseResult"), dict) and e["toolUseResult"].get("agentId"):
            r, tid = e["toolUseResult"], b.get("tool_use_id")
            f["calls"].setdefault(tid, {}).update(agent=r["agentId"], model=r.get("resolvedModel"))
            f["agents"][r["agentId"]] = tid
            if r.get("status") not in (None, "async_launched"):   # a foreground call ends with its result, not a notice
                f["ended"].setdefault(r["agentId"], {"status": r["status"], "ts": ts, "ms": r.get("totalDurationMs"), "tool": tid})


def _step(path, size):
    """The agent's latest tool call, as the console labels it: `Bash(python3 -m pytest …)`."""
    try:
        with open(path, "rb") as fh:
            fh.seek(max(0, size - STEP_TAIL))
            lines = fh.read(STEP_TAIL).decode("utf-8", "replace").splitlines()
    except OSError:
        return None
    for raw in reversed(lines):
        if '"tool_use"' not in raw:
            continue
        try:
            c = (json.loads(raw).get("message") or {}).get("content")
        except (ValueError, AttributeError):
            continue
        uses = [b for b in c if isinstance(b, dict) and b.get("type") == "tool_use"] if isinstance(c, list) else []
        if uses:
            return transcript._tool_label(uses[-1])
    return None


def _later(*ends):
    ends = [e for e in ends if e]
    return max(ends, key=lambda e: e.get("ts") or 0) if ends else None


def _state(end, last, since):
    """(state, ended): its notice — unless it wrote again after it (an interim report); no notice and a last write from
    before its session's process started = it ended without one (it ran in an earlier process)."""
    t = end and (end.get("ts") or last)
    if end and (last is None or t is None or last <= t + GRACE):
        return _ENDED.get(end.get("status"), "done"), t
    if since and last and last < since - GRACE:
        return "ended", last
    return "running", None


def _agent(sub, aid, main, notices, since):
    meta = _json(os.path.join(sub, f"agent-{aid}.meta.json")) or {}
    own = os.path.join(sub, f"agent-{aid}.jsonl")
    try:
        st = os.stat(own)
        last, size = st.st_mtime, st.st_size
    except OSError:
        last, size = None, 0
    parent = meta.get("parentAgentId")
    doc = notices.scan(os.path.join(sub, f"agent-{parent}.jsonl")) if parent else main
    tid = meta.get("toolUseId") or main["agents"].get(aid) or doc["agents"].get(aid)
    call = main["calls"].get(tid) or doc["calls"].get(tid) or {}
    state, ended = _state(_later(doc["ended"].get(aid), main["ended"].get(aid)), last, since)
    return {"id": aid, "type": meta.get("agentType") or call.get("type"), "label": meta.get("description") or call.get("label"),
            "model": call.get("model") or meta.get("model"), "state": state, "started": notices.first(own) or call.get("ts"),
            "ended": ended, "last": last, "step": notices.step(own, size) if state == "running" and size else None, "parent": parent}


def agent_list(path, notices, now, since=None):
    """A session's subagents for its tab: [{id, type, label, model, state, started, ended, last, step, parent}] — running,
    done, failed, stopped (killed) or ended (without a report); running first, then the newest; a finished one only within
    FINISHED_SHOWN. `since`: when the session's process started (its record's startedAt)."""
    sub = path[:-len(".jsonl")] + os.sep + "subagents" if path and path.endswith(".jsonl") else None
    try:
        names = os.listdir(sub) if sub else []
    except OSError:
        return []
    ids = sorted({m.group(1) for m in map(_AGENT_FILE.match, names) if m})
    if not ids:
        return []   # a session without agents: its transcript is never read
    main, out = notices.scan(path), []
    for aid in ids:
        a = _agent(sub, aid, main, notices, since)
        if a["state"] == "running" or now - (a["ended"] or a["last"] or 0) <= FINISHED_SHOWN:
            out.append(a)
    return sorted(out, key=lambda a: (a["state"] != "running", -(a["started"] or 0)))


# ---- tmux jobs ----
class TmuxProjects:
    """Each live tmux session's project: AFLEET_PROJECT in its environment (tmux-launch.sh pins the caller's, CFG-1007) and
    its start directory. One `list-sessions` per call; `show-environment` once per session, whose value never changes.
    Read-only verbs only. None = tmux could not be asked; {} = no server runs."""

    def __init__(self, run=None):
        self.run, self.known = run or subprocess.run, {}

    def _tmux(self, *args):
        try:
            return self.run(["tmux", *args], capture_output=True, text=True, timeout=2)
        except (OSError, subprocess.TimeoutExpired):
            return None

    def _project(self, name):
        r = self._tmux("show-environment", "-t", "=" + name, "AFLEET_PROJECT")
        m = re.match(r"^AFLEET_PROJECT=(.+)$", (r.stdout if r is not None and r.returncode == 0 else "").strip())
        return m.group(1).strip() if m else None

    def __call__(self):
        r = self._tmux("list-sessions", "-F", "#{session_name}\t#{session_created}\t#{session_path}")
        if r is None:
            return None
        if r.returncode != 0:
            return {} if ("no server running" in r.stderr or "No such file or directory" in r.stderr) else None
        out, seen = {}, set()
        for row in r.stdout.splitlines():
            name, created, path = (row.split("\t") + ["", ""])[:3]
            if not name:
                continue
            seen.add((name, created))
            if (name, created) not in self.known:
                self.known[(name, created)] = self._project(name)
            out[name] = {"project": self.known[(name, created)], "path": path or None}
        self.known = {k: v for k, v in self.known.items() if k in seen}
        return out


def project_of(entry, projects):
    """A tmux session's project: its AFLEET_PROJECT, else the registry project at its start directory (a worktree's
    stripped), else that directory's name — tmux-launch.sh's own fallback."""
    if not entry:
        return None
    if entry.get("project"):
        return entry["project"]
    path = os.path.normpath((entry.get("path") or "").split("/.claude/worktrees/")[0]) if entry.get("path") else ""
    if not path:
        return None
    return next((p["name"] for p in projects if p.get("path") and os.path.normpath(p["path"]) == path), os.path.basename(path))


def exit_code(log):
    """The rc tmux-launch.sh appends to a job's log (`EXIT_CODE: <rc>`), or None."""
    if not log:
        return None
    try:
        with open(log, "rb") as fh:
            fh.seek(max(0, os.path.getsize(log) - 4096))
            found = _EXIT.findall(fh.read().decode("utf-8", "replace"))
    except OSError:
        return None
    return int(found[-1]) if found else None


def jobs_by_project(entries, table, projects, leases=()):
    """{project: [job]} for the tabs: GPI's jobs (nightcare.gpi_entries) by the tmux session they run in; a job's GPU lease
    (AFD names a lease's job after its tmux session); a finished job's state from its exit code."""
    out = {}
    for job, op in entries:
        ts = op.get("tmux_session")
        proj = project_of((table or {}).get(ts), projects) if ts else None
        if not proj:
            continue
        gpu = next(({"amount": x.get("amount"), "unit": x.get("unit"), "queued": x.get("queued")} for x in leases or ()
                    if x.get("job") == ts and x.get("project") == proj), None)
        rc = exit_code(op.get("log_path")) if job["done"] else None
        out.setdefault(proj, []).append({"key": f"{ts}@{op.get('started')}", "label": job["label"], "detail": job["detail"],
                                         "pct": job["pct"], "seq": job["seq"], "state": ("failed" if rc else "done") if job["done"] else "running",
                                         "rc": rc, "started": op.get("started"), "ended": op.get("completed_at"), "gpu": gpu})
    return out


class Finished:
    """A finished job stays in its tab for FINISHED_SHOWN, although GPI forgets it after 60 s; in memory only."""

    def __init__(self):
        self.seen, self._lock = {}, threading.Lock()

    def keep(self, by_project, now):
        with self._lock:
            out = {p: list(rows) for p, rows in by_project.items()}
            present = {r["key"] for rows in by_project.values() for r in rows}
            for p, rows in by_project.items():
                self.seen.update({r["key"]: (p, r) for r in rows if r["state"] != "running"})
            for key, (p, r) in list(self.seen.items()):
                if now - (r.get("ended") or now) > FINISHED_SHOWN:
                    del self.seen[key]
                elif key not in present:
                    out.setdefault(p, []).append(r)
            return out


def redact(bg):
    """A confidential session's background work: what runs and since when, never what — no id, type, label, model, step. A
    job's key is its start (already shown), not its place in the list: the tabs' 'closed until' memory (CFG-1333) keys on it,
    and a list that shortens must not look like a new job."""
    return {"agents": [{**a, "id": None, "type": None, "label": None, "model": None, "step": None, "parent": None} for a in bg.get("agents", [])],
            "jobs": [{**j, "key": f"job-{j.get('started') or i}", "label": None, "detail": None} for i, j in enumerate(bg.get("jobs", []))]}
