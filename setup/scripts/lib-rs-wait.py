#!/usr/bin/env python3
"""lib-rs-wait.py — the wait Claude Code draws when a turn ends with work still running, read from the screen (CFG-1775).

  lib-rs-wait.py wait   < screen   exit 0 + two lines when the screen shows Claude Code waiting at the end of a turn: line 1 the wait
                                   line as drawn, line 2 its JSON — {"kind": "workflow", …} (lib-rs-screen.py workflow_wait /
                                   workflow_detail, CFG-1752/1756: "Waiting for N dynamic workflow(s) to finish") or {"kind": "agents",
                                   "count", "oldest"} (this file: "Waiting for N background agent(s) to finish"); exit 1 when neither
  lib-rs-wait.py agents < screen   the background-agent wait alone, the same two lines; exit 1 otherwise

Why a sibling of lib-rs-screen.py: that file stands at its size limit (CFG-171), so the new state lives here and borrows its renderer
and anchors, loaded by path (as aos/turn.py loads lib-rs-turn.py). Input as there: a script(1) log or already-rendered text (tmux
capture-pane, Konsole getAllDisplayedText).

The agent wait (a watched session, 2026-12-25 ~21:2x–22:1x, Claude Code 2.1.348): the model ended its turn while a background agent it had
started still ran; Claude Code drew `✻ Waiting for 1 background agent to finish`, held the turn and took no line — SendMessage, AFOS
lines and the caretaker's wakes reached the session only when the agent ended. The transcript says the same (lib-rs-turn.py: the
turn_duration row's pendingBackgroundAgentCount) and is the FIRST signal; this is the second, from the pane — the fallback when no
transcript can be read, and the source of `oldest`. No real capture of this screen exists yet (setup/tests/fixtures/cfg1775/README.md:
COMPOSED fixtures, from the wait line's exact text as AFOS's console draws it from real transcripts and the agent rows of a real
2.1.348 running-turn capture), so the rule is conservative and says where it assumes:
  - the wait line (AGENT_WAIT) must stand within WAIT_SPAN rows above the input box (a `❯` row under a rule), as the workflow rule
    (lib-rs-screen.py); with no box drawn under it, within AGENT_TAIL rows of the screen's last row;
  - a spinner line with a running timer anywhere (lib-rs-screen.py SPINNER_LINE: "✽ Orchestrating… (23m 23s …)") means a turn runs
    and the wait line is history;
  - the status row's "esc to interrupt" is NOT a refusal here, unlike the workflow rule: whether Claude Code shows it during this
    wait is unmeasured (CFG-1775 (c));
  - `oldest` is the longest runtime on the agent rows Claude Code 2.1.348 draws under the status row — `◯ <type>  <task>… <runtime>
    · ↓ <tokens> tokens` (real capture: fixtures/cfg1752/running-turn-cc348-real.txt) — written without spaces ("14m23s"); null when
    no row shows one. The count is the wait line's.
Library, not an afx verb (afx skips lib-*). Standard library only.
"""
import importlib.util
import json
import os
import re
import sys


def _screen_lib():
    """lib-rs-screen.py beside this file (RS_SCREEN_PY names another), as a module: its renderer and anchors."""
    path = os.environ.get("RS_SCREEN_PY") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib-rs-screen.py")
    spec = importlib.util.spec_from_file_location("lib_rs_screen", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


S = _screen_lib()
AGENT_WAIT = re.compile(r"Waiting for (\d+) background agents? to finish")
AGENT_TAIL = 16   # rows: with no input box drawn under it, the wait line stands this close to the screen's end (status row + agent rows)
# an agent row: the state glyph, the agent's type, two or more spaces, its task (Claude Code's verb or the description, cut with …),
# optionally its runtime and its tokens; a workflow progress row (a ▰▱ bar) is not one
AGENT_ROW = re.compile(r"^\s*◯\s+(?P<type>\S+)\s{2,}(?P<task>.*?)(?:\s+(?P<runtime>(?:\d+h\s*)?(?:\d+m\s*)?\d+s))?"
                       r"(?:\s*·\s*↓\s*(?P<tokens>[\d.]+[kKmM]?)\s*tokens)?\s*$")
RUNTIME = re.compile(r"(?:(\d+)h\s*)?(?:(\d+)m\s*)?(\d+)s")


def agent_wait(rows):
    """The row saying Claude Code waits for background agents at the end of a turn — or None (module docstring): no spinner line
    with a running timer anywhere; the LAST wait line within WAIT_SPAN rows above the input box drawn under it, or, with no box
    under it, within AGENT_TAIL rows of the screen's end."""
    if any(S.SPINNER_LINE.match(r) for r in rows):
        return None
    k = max((i for i, r in enumerate(rows) if AGENT_WAIT.search(r)), default=None)
    if k is None:
        return None
    box = next((i for i in range(k + 1, len(rows)) if S.BOXROW.match(rows[i]) and S.RULE.match(rows[i - 1])), None)
    near = box - k <= S.WAIT_SPAN if box is not None else len(rows) - 1 - k <= AGENT_TAIL
    return rows[k].strip() if near else None


def _seconds(runtime):
    h, m, s = RUNTIME.match(runtime).groups()
    return int(h or 0) * 3600 + int(m or 0) * 60 + int(s)


def agent_detail(rows, wait_line):
    """{kind, count, oldest} for a wait `agent_wait` found: the count from its line, oldest the longest runtime on the agent rows
    (AGENT_ROW), spaces removed; null when no row shows one."""
    m = AGENT_WAIT.search(wait_line or "")
    best, oldest = -1, None
    for r in rows:
        a = AGENT_ROW.match(r)
        if not a or not a.group("runtime") or "▰" in r or "▱" in r:
            continue
        secs = _seconds(a.group("runtime"))
        if secs > best:
            best, oldest = secs, a.group("runtime").replace(" ", "")
    return {"kind": "agents", "count": int(m.group(1)) if m else None, "oldest": oldest}


def agents(rows):
    """(line, detail) of the agent wait the screen shows, else None."""
    hit = agent_wait(rows)
    return (hit, agent_detail(rows, hit)) if hit else None


def wait(rows):
    """(line, detail) of the wait the screen shows — the workflow wait by lib-rs-screen.py's rule first, else the agent wait — or None."""
    hit = S.workflow_wait(rows)
    if hit:
        return hit, S.workflow_detail(rows, hit)
    return agents(rows)


def main(argv):
    if len(argv) != 2 or argv[1] not in ("wait", "agents"):
        sys.stderr.write(__doc__.split("\n\n")[0] + "\n")
        return 2
    raw, cols = S.read_input()
    rows = S.render(raw, cols)
    found = wait(rows) if argv[1] == "wait" else agents(rows)
    if not found:
        return 1
    print(found[0])
    print(json.dumps(found[1], ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
