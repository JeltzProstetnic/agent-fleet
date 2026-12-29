#!/usr/bin/env python3
"""lib-rs-turn.py — is a Claude Code session's TURN over, read from its transcript (CFG-1752).

  lib-rs-turn.py over <transcript>   exit 0 when the turn is over — the last conversation row is the assistant's and either its
                                     only open tool calls are Workflow calls (the Workflow tool answers when its script ends,
                                     hours later, while Claude Code hands the prompt back) or no call is open and the turn's
                                     end is recorded (system/turn_duration); exit 1 mid-turn; exit 2 unreadable. One line on
                                     stdout: `over: <why>` / `mid-turn: <why>` / `unreadable: <why>`.
  lib-rs-turn.py agents <transcript> CFG-1775: exit 0 + `<n> <since> <launched>` when the last turn ended into Claude Code's
                                     foreground wait for its background agents — n the turn_duration row's pendingBackgroundAgentCount,
                                     since that row's time (epoch s, or -), launched the launch time of the oldest background agent
                                     still pending in the tail (epoch s, or -); exit 1 (`0 - -`) otherwise; exit 2 unreadable

CFG-1775 (a watched session, 2026-12-25 ~21:2x–22:1x): a turn that ends while background agents it started still run is not over either.
Claude Code 2.1.348 draws `✻ Waiting for N background agent(s) to finish`, holds the turn and takes no line until they end —
SendMessage, AFOS lines and the caretaker's wakes reached that session only 50 min later, when its agent ended. The transcript
says so exactly: the turn_duration row that closes the turn carries pendingBackgroundAgentCount (Claude Code's own field; AFOS's
ccconsole.py draws the wait line from it). `over` then answers `mid-turn: waiting for N background agents to finish since
<epoch|-> (oldest launched <epoch|->) — …` — the opening up to the closing parenthesis is a FORMAT other scripts parse
(remote-session-nudge.sh rs_agent_reason, lib-care-agentwait.sh), so change it only with them. A pending agent is an `Agent`
call whose result says it was launched asynchronously (toolUseResult status async_launched / isAsync, or "Async agent launched"),
less those a `<task-notification>` row names afterwards by task-id or tool-use-id — except one saying the agent "may resume on
its own" (it stopped with background work of its own; Claude Code still counts it).
CFG-1796 (fleet-care 2026-12-27 00:00): the "takes no line" above was wrong for TYPED lines — a project showed that wait over an empty
prompt and Claude Code takes a typed line then; AFOS and remote-session-nudge.sh type into such a session (the agents' wait is no
turn in flight). `over` still answers mid-turn for it on purpose: the caretaker must not restart a session whose agents still run.

Why this exists: Claude Code 2.1.348 writes the session record's status "busy" for the whole time a Workflow runs, though the
turn is over, the screen shows the empty `❯` prompt under "✻ Waiting for 1 dynamic workflow to finish" and a typed line is
taken exactly as when idle (measured 2026-12-24 ~18:5x; the user: "session appears idle but messages queue up"). The
record alone cannot tell that state from a turn in flight; the transcript can — and it is the FIRST of two signals (the second
is the screen, lib-rs-screen.py `workflow`), both read by the typing driver (remote-session-nudge.sh rs_nudge_turn) and by
AFOS (prototypes/aos-shell/aos/turn.py loads this file in process). The care watch reads it too (global/hooks/lib-care-restart.sh
care_turn_state, CFG-1700): a record that says "shell" (a background shell, Monitor or agent runs on after the turn) is idle for
the caretaker's restarts once `over` says so. This is the ONE place the rule lives.

Mid-turn, never typed into: his prompt or a harness notice (a background task's notification, an agent's report, a slash
command's rows) without its reply yet; a tool result the model is answering; any tool call but a Workflow still open; a queued
line (attachment queued_command, or a queue-operation) about to be submitted; a reply written whose turn end is not recorded yet
(Claude Code writes the turn_duration row after its Stop hooks return). Meta user rows of the local-command family (a slash
command's caveat, command and output) and every other row kind change nothing; any other meta user row counts as a prompt or
notice (M1). The judgement is conservative on purpose: when in doubt the turn is not over, and the line waits as it did before.

Reads the transcript's tail only (RS_TURN_TAIL bytes, default 262144 — remote-session's RS_ASK_TAIL), the first (possibly cut)
line dropped. Library, not an afx verb (afx skips lib-*). No dependencies beyond the standard library.
"""
import json
import os
import re
import sys
from datetime import datetime

TAIL = int(os.environ.get("RS_TURN_TAIL") or 262144)
WORKFLOW_TOOLS = ("Workflow",)   # the tool whose open call leaves the prompt free: Claude Code's Workflow tool
AGENT_TOOLS = ("Agent",)         # the tool whose asynchronous launch leaves a background agent running (CFG-1775)
RESUME_NOTE = "may resume on its own"   # a notification of an agent that stopped with background work of its own: still pending
TASK_ID = re.compile(r"<task-id>\s*([^<\s]+)\s*</task-id>")
TOOL_USE_ID = re.compile(r"<tool-use-id>\s*([^<\s]+)\s*</tool-use-id>")
# Claude Code's own bookkeeping of a slash command typed at the console — the caveat, the command, its output — written as
# user rows marked isMeta: no turn follows them. Any OTHER meta user row (M1, the CFG-1752 review: defence in depth — every
# task-notification row measured in recent transcripts is non-meta) is a prompt or notice the model will answer.
LOCAL_COMMAND = ("<local-command-", "<command-name>", "<command-message>", "<command-args>")


def _text(content):
    if isinstance(content, list):
        return " ".join(str(b.get("text") or "") for b in content if isinstance(b, dict) and b.get("type") == "text")
    return content if isinstance(content, str) else ""


def _local_command(content):
    return _text(content).lstrip().startswith(LOCAL_COMMAND)


def rows(path, tail=TAIL):
    """The JSON rows of the transcript's tail, in order. OSError for an unreadable file (the CLI's exit 2)."""
    size = os.path.getsize(path)
    with open(path, "rb") as fh:
        fh.seek(max(0, size - tail))
        lines = fh.read().decode("utf-8", "replace").splitlines()
    if size > tail and lines:
        lines = lines[1:]
    out = []
    for line in lines:
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if isinstance(e, dict):
            out.append(e)
    return out


def _epoch(ts):
    """A row's ISO timestamp as epoch seconds (int), else None."""
    try:
        return int(datetime.fromisoformat(str(ts).replace("Z", "+00:00")).timestamp())
    except (TypeError, ValueError):
        return None


def _scan(events):
    """One pass over the rows: last (the last conversation row: ("assistant",) or ("user", why)), open (tool_use id → name, less
    those answered), ended / queued / pending / since (after the last conversation row: the turn's end recorded; a line queued; the
    turn_duration row's pendingBackgroundAgentCount and time), calls (Agent tool_use id → its time), launched (agent id →
    (launch time, tool_use id) of background agents not yet reported finished)."""
    st = {"last": None, "open": {}, "ended": False, "queued": False, "pending": 0, "since": None, "calls": {}, "launched": {}}
    for e in events:
        kind = e.get("type")
        if kind == "assistant":
            content = (e.get("message") or {}).get("content")
            for b in content if isinstance(content, list) else []:
                if isinstance(b, dict) and b.get("type") == "tool_use" and b.get("id"):
                    st["open"][b["id"]] = str(b.get("name") or "a tool")
                    if st["open"][b["id"]] in AGENT_TOOLS:
                        st["calls"][b["id"]] = _epoch(e.get("timestamp"))
            st.update(last=("assistant",), ended=False, queued=False, pending=0, waiting=[])
        elif kind == "user":
            _scan_user(st, e)
        elif kind == "system" and e.get("subtype") == "turn_duration":
            n = e.get("pendingBackgroundAgentCount")
            st.update(ended=True, pending=n if isinstance(n, int) and not isinstance(n, bool) and n > 0 else 0, since=_epoch(e.get("timestamp")))
        elif kind == "queue-operation":
            _scan_queue(st, e)
        elif kind == "attachment" and (e.get("attachment") or {}).get("type") == "queued_command":
            st["queued"] = True
    st["queued"] = st["queued"] or bool(st.get("waiting"))
    return st


def _scan_queue(st, e):
    """CFG-1810: Claude Code's queue rows — `enqueue` puts a line in, `dequeue` takes it out to submit it (still queued until its
    user row resets the scan), `remove` drops it unsubmitted. Only a line still in the queue holds the turn: a background task's
    notification enqueued and removed while the session sat idle (cfg 2026-12-29 16:28) read as 'a queued line is about to be
    submitted' for good, and AFOS refused every typed line of the owner's while background agents ran."""
    waiting = st.setdefault("waiting", [])
    op, content = e.get("operation"), e.get("content")
    if op == "remove":
        if content in waiting:
            waiting.remove(content)
        return
    if op == "dequeue":
        if content in waiting:
            waiting.remove(content)
        st["queued"] = True
        return
    waiting.append(content)


def _scan_user(st, e):
    """A user row into the scan: tool results close calls (an Agent's asynchronous launch opens a pending agent), a task
    notification closes the agent it names, any other row is a prompt or notice (the local-command family changes nothing)."""
    content = (e.get("message") or {}).get("content")
    meta = bool(e.get("isMeta"))
    if meta and _local_command(content):
        return
    results = [b for b in content if isinstance(b, dict) and b.get("type") == "tool_result"] if isinstance(content, list) else []
    for b in results:
        tid = b.get("tool_use_id")
        st["open"].pop(tid, None)
        if tid in st["calls"]:
            tur = e.get("toolUseResult") if isinstance(e.get("toolUseResult"), dict) else {}
            if tur.get("status") == "async_launched" or tur.get("isAsync") is True or "Async agent launched" in _text(b.get("content")):
                st["launched"][str(tur.get("agentId") or tid)] = (st["calls"][tid], tid)
            del st["calls"][tid]
    text = _text(content)
    if "<task-notification>" in text and RESUME_NOTE not in text:
        tid, tool = TASK_ID.search(text), TOOL_USE_ID.search(text)
        for aid in [a for a, (_, t) in st["launched"].items() if (tid and a == tid.group(1)) or (tool and t == tool.group(1))]:
            del st["launched"][aid]
    st.update(last=("user", "a tool result is in and the model answers it" if results else
                    f"a prompt or notice{' (marked meta)' if meta else ''} waits for its reply"),
              ended=False, queued=False, pending=0, waiting=[])


def agent_wait_reason(st):
    """The FORMAT other scripts parse (module docstring): the count, the wait's start and the oldest pending launch, then the why."""
    n, since, launched = st["pending"], st["since"], min((t for t, _ in st["launched"].values() if t is not None), default=None)
    return (f"waiting for {n} background agent{'s' if n != 1 else ''} to finish since {since if since is not None else '-'} "
            f"(oldest launched {launched if launched is not None else '-'}) — the turn's work is done, its agents still run (CFG-1775); "
            f"a typed line is taken (CFG-1796)")


def judge(events):
    """(over, why) for the rows of a transcript's tail — the rule in the module docstring."""
    st = _scan(events)
    if st["last"] is None:
        return False, "no conversation rows in the transcript's tail"
    if st["last"][0] == "user":
        return False, st["last"][1]
    others = sorted({n for n in st["open"].values() if n not in WORKFLOW_TOOLS})
    if others:
        return False, f"a tool call is still running ({', '.join(others)})"
    if st["queued"]:
        return False, "a queued line is about to be submitted"
    if st["pending"]:
        return False, agent_wait_reason(st)
    wf = [n for n in st["open"].values() if n in WORKFLOW_TOOLS]
    if wf:
        return True, f"only {len(wf)} Workflow call{'s' if len(wf) > 1 else ''} still running — the turn waits for nothing else"
    if st["ended"]:
        return True, "the turn ended (its turn_duration row is written)"
    return False, "the reply is written but the turn's end is not recorded yet"


def agents(events):
    """(n, since, launched) of the agent wait the last turn ended into (CFG-1775, the `agents` verb) — (0, None, None) otherwise."""
    st = _scan(events)
    if not st["pending"]:
        return 0, None, None
    return st["pending"], st["since"], min((t for t, _ in st["launched"].values() if t is not None), default=None)


def agents_state(path, tail=TAIL):
    """agents() for the transcript at `path`; (0, None, None) when there is none or it cannot be read (AFOS, in process)."""
    if not path:
        return 0, None, None
    try:
        return agents(rows(path, tail))
    except OSError:
        return 0, None, None


def state(path, tail=TAIL):
    """(over, why) for the transcript at `path`; (False, why) when there is none or it cannot be read."""
    if not path:
        return False, "no transcript"
    try:
        return judge(rows(path, tail))
    except OSError as e:
        return False, f"the transcript cannot be read ({e.strerror or e})"


def main(argv):
    if len(argv) != 3 or argv[1] not in ("over", "agents"):
        sys.stderr.write(__doc__.split("\n\n")[0] + "\n")
        return 2
    try:
        events = rows(argv[2])
    except OSError as e:
        print(f"unreadable: {e.strerror or e}")
        return 2
    if argv[1] == "agents":   # CFG-1775: `<n> <since> <launched>`, 0 while the last turn waits for its background agents
        n, since, launched = agents(events)
        print(f"{n} {'-' if since is None else since} {'-' if launched is None else launched}")
        return 0 if n else 1
    over, why = judge(events)
    print(f"{'over' if over else 'mid-turn'}: {why}")
    return 0 if over else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
