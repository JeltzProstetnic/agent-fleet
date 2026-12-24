"""Each persona's sessions, accumulated (CFG-1289, UN-122). The DEV: "the accumulated session state of each persona must be
reflected in the ui … colored dots mark the number of sessions with them active, with color coded states".

Which persona a session belongs to (Q-1289, whose session): the persona answering there now — the bold name the latest assistant
reply opens with ("**Companion** — …", the fleet's persona rule), before any such reply the PERSONA the SessionStart hook
injected (its hook_success attachment at the head of the transcript), else nobody here (the server's default: the
Coordinator). A session's
state comes only from signals the shell already reads — nothing is invented:
  error      a background job or agent of the session failed in the last 30 min (CFG-1270's ✕)
  question   an open AskUserQuestion in its transcript, or its record says waiting (CFG-1283)
  gpu        the project waits in AFD's queue for a card (any machine's, CFG-1284/1679 lease data)
  restarting its automatic cls runs (CFG-1242: the flag's woken / running states)
  working    the record says busy;  idle  the record says idle or shell (CFG-1736: a background job only; CFG-1752: a busy record
             whose session only waits for a Workflow it handed the prompt back from arrives here as shell — server.status_now);
  off        no live session
A persona on a brain of her own (UN-102) gets one dot for that brain: LM Studio's states, the Z8's (aos/endpoint.py: unset /
off / refused / ready — CFG-1297), or for a cloud brain idle / working. unloaded = a local model not loaded, or the Z8 not set
up or freed for another job (grey hollow). No persona is ever "off" by a switch: a local Coordinator, where an installation
has one, is on beside the Coordinator (Q-LOCAL-ON).
"""
import json
import os
import re
from datetime import datetime, timezone

URGENCY = ("error", "question", "gpu", "restarting", "working", "idle", "off", "unloaded")   # Q-1289-ONEDOT
TAIL = 262144       # bytes of a transcript's end read for the latest reply and the open question (remote-session's RS_ASK_TAIL)
HEAD = 262144       # bytes of its start read for the SessionStart hook's PERSONA
_BOLD = re.compile(r"^\s*\*\*([^*\n]{1,40}?)\*\*")
_HOOK_PERSONA = re.compile(r"PERSONA: ([A-Za-z][A-Za-z0-9_-]*)")


def rank(state):
    return URGENCY.index(state) if state in URGENCY else len(URGENCY)


def when(ts):
    """An ISO timestamp (the transcript's, "2026-12-04T21:00:00.000Z") as epoch seconds, or None."""
    if not isinstance(ts, str) or not ts:
        return None
    try:
        return datetime.fromisoformat(ts.replace("Z", "+00:00")).astimezone(timezone.utc).timestamp()
    except ValueError:
        return None


def _lines(path, start, size):
    try:
        with open(path, "rb") as fh:
            fh.seek(start)
            return fh.read(size).decode("utf-8", errors="replace").splitlines()
    except (OSError, TypeError, ValueError):
        return []


def _events(lines):
    for line in lines:
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if isinstance(e, dict):
            yield e


def hook_persona(events, names):
    """The PERSONA the SessionStart hook injected (its hook_success attachment), as a persona key, or None."""
    found = None
    for e in events:
        a = e.get("attachment")
        if not isinstance(a, dict) or not str(a.get("hookName") or "").startswith("SessionStart"):
            continue
        m = _HOOK_PERSONA.search(str(a.get("content") or ""))
        if m:
            found = names.get(m.group(1).lower(), found)
    return found


def head_persona(path, names, head=HEAD):
    """The PERSONA the SessionStart hook injected into the transcript at `path` (its head), as a persona key, or None — whom the
    session started with (CFG-1456: the replies before any bold name are hers)."""
    return hook_persona(_events(_lines(path, 0, head)), names) if path else None


def _first_text(e):
    content = (e.get("message") or {}).get("content")
    if not isinstance(content, list):
        return None
    for b in content:
        if isinstance(b, dict) and b.get("type") == "text" and str(b.get("text") or "").strip():
            return b["text"]
    return None


def scan(path, names, tail=TAIL, head=HEAD):
    """{"persona": key or None, "asked_at": epoch or None} for a session's transcript: the persona answering there now and
    when the open AskUserQuestion was asked (the oldest unanswered one: waited on longest, Q-1289-MULTIQ)."""
    out = {"persona": None, "asked_at": None}
    if not path:
        return out
    try:
        size = os.path.getsize(path)
    except (OSError, TypeError):
        return out
    tail_lines = _lines(path, max(0, size - tail), tail)
    if size > tail and tail_lines:
        tail_lines = tail_lines[1:]   # the first line may be cut
    spoke, asked, answered = None, [], set()
    for e in _events(tail_lines):
        if e.get("type") == "assistant":
            text = _first_text(e)
            if text:
                m = _BOLD.match(text)
                key = names.get(m.group(1).strip().lower()) if m else None
                if key:
                    spoke = key
        content = (e.get("message") or {}).get("content")
        for b in content if isinstance(content, list) else []:
            if isinstance(b, dict) and b.get("type") == "tool_use" and b.get("name") == "AskUserQuestion" and b.get("id"):
                asked.append((b["id"], when(e.get("timestamp"))))
            elif isinstance(b, dict) and b.get("type") == "tool_result":
                answered.add(b.get("tool_use_id"))
    open_ts = [ts for qid, ts in asked if qid not in answered]
    if open_ts:
        known = [t for t in open_ts if t is not None]
        out["asked_at"] = min(known) if known else None
    if spoke:
        out["persona"] = spoke
        return out
    head_lines = _lines(path, 0, head) if size > tail else tail_lines
    out["persona"] = hook_persona(_events(head_lines), names)
    return out


def session_state(status, question=False, gpu=False, restarting=False, failed=None):
    """A live session's state from its signals (the docstring above); the most urgent signal wins."""
    if not status:
        return "off"
    if failed:
        return "error"
    if question or status == "waiting":
        return "question"
    if gpu:
        return "gpu"
    if restarting:
        return "restarting"
    if status == "busy":   # CFG-1736: "shell" = the turn is over, a background shell / Monitor / agent runs — idle, as Claude Code shows it
        return "working"
    return "idle"


def brain_state(local, busy=False):
    """The dot of a persona on her own brain (UN-102). local: LM Studio's state (aos/lmstudio.py), the Z8's (aos/endpoint.py)
    or None for a cloud brain."""
    if local in ("off", "disabled", "unset"):
        return "unloaded"
    if local == "waiting":
        return "gpu"
    if local in ("starting", "loading"):
        return "working"
    if local in ("error", "unreachable", "refused"):
        return "error"
    return "working" if busy else "idle"


def failed_why(bg, confidential):
    """Why a session is in error: its failed job or agent of the last 30 min (CFG-1270), named unless confidential."""
    if not isinstance(bg, dict):
        return None
    for j in bg.get("jobs") or []:
        if j.get("state") == "failed":
            if confidential or not j.get("label"):
                return "a job failed"
            return f"{j['label']} exited {j.get('rc')}" if j.get("rc") is not None else f"{j['label']} failed"
    for a in bg.get("agents") or []:
        if a.get("state") == "failed":
            if confidential or not (a.get("label") or a.get("type")):
                return "an agent failed"
            return f"agent {a.get('label') or a.get('type')} failed"
    return None


def gpu_queue(leases, project):
    """The project's place in AFD's GPU queue (nightcare.lease_tasks rows), or None."""
    for t in leases or []:
        if t.get("kind") == "lease" and t.get("project") == project and t.get("queued") is not None:
            return f"waiting for the GPU (queue #{t['queued']}, {t.get('job') or 'job'})"
    return None


def sort_dots(dots):
    return sorted(dots, key=lambda d: (rank(d["state"]), d.get("since") if d.get("since") is not None else float("inf")))
