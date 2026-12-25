#!/usr/bin/env python3
"""lib-rs-turn.py — is a Claude Code session's TURN over, read from its transcript (CFG-1752).

  lib-rs-turn.py over <transcript>   exit 0 when the turn is over — the last conversation row is the assistant's and either its
                                     only open tool calls are Workflow calls (the Workflow tool answers when its script ends,
                                     hours later, while Claude Code hands the prompt back) or no call is open and the turn's
                                     end is recorded (system/turn_duration); exit 1 mid-turn; exit 2 unreadable. One line on
                                     stdout: `over: <why>` / `mid-turn: <why>` / `unreadable: <why>`.

Why this exists: Claude Code 2.1.348 writes the session record's status "busy" for the whole time a Workflow runs, though the
turn is over, the screen shows the empty `❯` prompt under "✻ Waiting for 1 dynamic workflow to finish" and a typed line is
taken exactly as when idle (measured 2026-12-24 ~18:5x; the user: "session appears idle but messages queue up"). The
record alone cannot tell that state from a turn in flight; the transcript can — and it is the FIRST of two signals (the second
is the screen, lib-rs-screen.py `workflow`), both read by the typing driver (remote-session-nudge.sh rs_workflow_wait) and by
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
import sys

TAIL = int(os.environ.get("RS_TURN_TAIL") or 262144)
WORKFLOW_TOOLS = ("Workflow",)   # the tool whose open call leaves the prompt free: Claude Code's Workflow tool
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


def judge(events):
    """(over, why) for the rows of a transcript's tail — the rule in the module docstring."""
    last = None              # the last conversation row: ("assistant",) or ("user", why)
    open_calls = {}          # tool_use id → tool name, less those answered by a tool_result
    ended = queued = False   # after the last conversation row: the turn's end recorded; a line queued for submission
    for e in events:
        kind = e.get("type")
        if kind == "assistant":
            content = (e.get("message") or {}).get("content")
            for b in content if isinstance(content, list) else []:
                if isinstance(b, dict) and b.get("type") == "tool_use" and b.get("id"):
                    open_calls[b["id"]] = str(b.get("name") or "a tool")
            last, ended, queued = ("assistant",), False, False
        elif kind == "user":
            content = (e.get("message") or {}).get("content")
            meta = bool(e.get("isMeta"))
            if meta and _local_command(content):
                continue
            results = [b for b in content if isinstance(b, dict) and b.get("type") == "tool_result"] if isinstance(content, list) else []
            for b in results:
                open_calls.pop(b.get("tool_use_id"), None)
            last = ("user", "a tool result is in and the model answers it" if results else
                    f"a prompt or notice{' (marked meta)' if meta else ''} waits for its reply")
            ended = queued = False
        elif kind == "system" and e.get("subtype") == "turn_duration":
            ended = True
        elif kind == "queue-operation" or (kind == "attachment" and (e.get("attachment") or {}).get("type") == "queued_command"):
            queued = True
    if last is None:
        return False, "no conversation rows in the transcript's tail"
    if last[0] == "user":
        return False, last[1]
    others = sorted({n for n in open_calls.values() if n not in WORKFLOW_TOOLS})
    if others:
        return False, f"a tool call is still running ({', '.join(others)})"
    if queued:
        return False, "a queued line is about to be submitted"
    wf = [n for n in open_calls.values() if n in WORKFLOW_TOOLS]
    if wf:
        return True, f"only {len(wf)} Workflow call{'s' if len(wf) > 1 else ''} still running — the turn waits for nothing else"
    if ended:
        return True, "the turn ended (its turn_duration row is written)"
    return False, "the reply is written but the turn's end is not recorded yet"


def state(path, tail=TAIL):
    """(over, why) for the transcript at `path`; (False, why) when there is none or it cannot be read."""
    if not path:
        return False, "no transcript"
    try:
        return judge(rows(path, tail))
    except OSError as e:
        return False, f"the transcript cannot be read ({e.strerror or e})"


def main(argv):
    if len(argv) != 3 or argv[1] != "over":
        sys.stderr.write(__doc__.split("\n\n")[0] + "\n")
        return 2
    try:
        events = rows(argv[2])
    except OSError as e:
        print(f"unreadable: {e.strerror or e}")
        return 2
    over, why = judge(events)
    print(f"{'over' if over else 'mid-turn'}: {why}")
    return 0 if over else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
