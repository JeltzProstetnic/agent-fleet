"""CFG-1752 — a session whose record says "busy" while Claude Code only waits for a Workflow it has already handed the prompt back
from (measured 2026-12-24 ~18:5x on Claude Code 2.1.348: the screen shows the empty `❯` prompt under "✻ Waiting for 1 dynamic
workflow to finish" and a progress row, the record says busy, and a typed line is taken exactly as when idle; the user:
"session appears idle but messages queue up"). The ONE transcript rule lives in the fleet's setup/scripts/lib-rs-turn.py — the
typing driver's gate (remote-session-nudge.sh) runs the same file — and AFOS loads it in process (aos/turn.py) as the cheap first
check; only when it passes does AFOS ask the driver's read-only probe (`remote-session-nudge.sh <pid> --probe`: the screen) before it
treats the session as idle ("shell", CFG-1736). The hard rule: a session mid-turn — the model answering, a tool other than the
Workflow running, a queued line about to go in — is NEVER typed into, whatever the screen says."""
import json
import stat
import subprocess
import sys
from pathlib import Path

import pytest

from aos import turn

ROOT = Path(__file__).resolve().parents[3]
LIB = ROOT / "setup" / "scripts" / "lib-rs-turn.py"
TS = "2026-12-24T18:50:00.000Z"
_N = iter(range(1, 100_000))


def _row(kind, **kw):
    return dict({"type": kind, "uuid": f"r{next(_N):05d}", "timestamp": TS, "sessionId": "s-wf"}, **kw)


def prompt(text="run the backlog sweep as a workflow"):
    return _row("user", message={"role": "user", "content": text}, origin={"kind": "human"})


def notice(text="<task-notification>\n<task-id>t1</task-id>\n<summary>Background command finished</summary>\n</task-notification>"):
    return _row("user", message={"role": "user", "content": text}, origin={"kind": "task-notification"})


def reply(text, mid="m1"):
    return _row("assistant", message={"role": "assistant", "id": mid, "content": [{"type": "text", "text": text}]})


def call(name, tid, mid="m1", **inp):
    return _row("assistant", message={"role": "assistant", "id": mid, "content": [{"type": "tool_use", "id": tid, "name": name, "input": inp}]})


def result(tid, text="ok"):
    return _row("user", message={"role": "user", "content": [{"type": "tool_result", "tool_use_id": tid, "content": text}]})


def ended(ms=1200):
    return _row("system", subtype="turn_duration", durationMs=ms, content=f"Turn duration: {ms} ms", level="info")


def queued(text="and this one too"):
    return _row("attachment", attachment={"type": "queued_command", "prompt": text, "commandMode": "prompt", "origin": {"kind": "human"}})


def caveat():
    return _row("user", isMeta=True, message={"role": "user", "content": "<local-command-caveat>Caveat: local commands.</local-command-caveat>"})


# M1 (the CFG-1752 review): a META user row that is not of the local-command family is still a prompt or notice the model will
# answer — defence in depth (measured: every task-notification row in recent transcripts is non-meta); the local-command family
# (<local-command-caveat>, <local-command-stdout>, <command-name> …) is Claude Code's own bookkeeping and changes nothing
def meta_notice():
    return _row("user", isMeta=True, origin={"kind": "task-notification"},
                message={"role": "user", "content": "<task-notification>\n<task-id>t2</task-id>\n<summary>Agent finished</summary>\n</task-notification>"})


def meta_cmd():
    return _row("user", isMeta=True, message={"role": "user", "content": [{"type": "text", "text": "<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args>opus</command-args>"}]})


def meta_stdout():
    return _row("user", isMeta=True, message={"role": "user", "content": "<local-command-stdout>Set model to opus</local-command-stdout>"})


def write_rows(path, rows):
    Path(path).write_text("".join(json.dumps(r) + "\n" for r in rows), encoding="utf-8")
    return str(path)


# The prompt handed back while a Workflow runs — the two shapes a Workflow call can take in the transcript: the call still open
# (the tool answers when the script ends), or returned at once with the reply written and the turn ended (system/turn_duration).
WF_OPEN = [prompt(), reply("Starting the sweep as a workflow — two steps."), call("Workflow", "wf1", "m2", script="export const meta = {}")]
WF_RETURNED = [prompt(), call("Workflow", "wf1"), result("wf1", "Workflow started (runId wf-1)"), reply("The sweep runs; I report when it ends.", "m2"), ended()]
IDLE_ENDED = [prompt("hi"), reply("Hello."), ended()]
WF_OPEN_CAVEAT = WF_OPEN + [caveat()]
# Mid-turn: never typed into
MID_PROMPT = [prompt()]
MID_TOOL = [prompt(), call("Bash", "b1", command="pytest -q")]
MID_RESULT = [prompt(), call("Bash", "b1", command="pytest -q"), result("b1", "3 passed")]
WF_AND_TOOL = [prompt(), call("Workflow", "wf1"), call("Bash", "b1", "m1", command="ls")]
WF_OPEN_QUEUED = WF_OPEN + [queued()]
WF_OPEN_NOTICE = WF_OPEN + [notice()]
WF_DONE_ANSWERING = WF_OPEN + [result("wf1", '{"ok": true}')]
WF_RETURNED_NO_END = WF_RETURNED[:-1]
WF_OPEN_LOCAL_CMD = WF_OPEN + [meta_cmd(), meta_stdout()]   # a /model typed at its console: bookkeeping rows, no turn
WF_OPEN_META_NOTICE = WF_OPEN + [meta_notice()]              # a notice marked meta: still a turn the model will take (M1)
OVER = {"wf-open": WF_OPEN, "wf-returned": WF_RETURNED, "idle-ended": IDLE_ENDED, "wf-open-caveat": WF_OPEN_CAVEAT,
        "wf-open-local-cmd": WF_OPEN_LOCAL_CMD}
MID = {"prompt": MID_PROMPT, "tool": MID_TOOL, "result": MID_RESULT, "wf+tool": WF_AND_TOOL, "queued": WF_OPEN_QUEUED,
       "notice": WF_OPEN_NOTICE, "wf-done": WF_DONE_ANSWERING, "no-end": WF_RETURNED_NO_END, "meta-notice": WF_OPEN_META_NOTICE}


def _lib():
    lib = turn.load_lib(str(LIB))
    assert lib is not None, f"the fleet's {LIB} must load as a module"
    return lib


# CFG-1765: did a prompt reach the session since a moment (the wake whose verdict never came in time)? A prompt — his line, the
# wake word, a harness notice the hook also runs on — counts; a tool result, Claude Code's own local-command bookkeeping, a row
# without a time, and everything before the moment do not.
def _at(row, t):
    from datetime import datetime, timezone
    return dict(row, timestamp=datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.") + f"{int((t % 1) * 1000):03d}Z")


def test_a_prompt_since_the_wake_is_seen_and_results_bookkeeping_and_older_rows_are_not(tmp_path):
    t0 = 1766680000.0
    p = tmp_path / "t.jsonl"
    assert turn.prompt_since(None, t0) is False and turn.prompt_since(str(tmp_path / "none.jsonl"), t0) is False
    write_rows(p, [_at(prompt("earlier"), t0 - 5), _at(reply("ok"), t0 - 4), _at(ended(), t0 - 3)])
    assert turn.prompt_since(str(p), t0) is False, "everything before the moment"
    write_rows(p, [_at(prompt("earlier"), t0 - 5), _at(result("b1"), t0 + 1)])
    assert turn.prompt_since(str(p), t0) is False, "a tool result is the model's turn, not a prompt"
    write_rows(p, [_at(prompt("earlier"), t0 - 5), _at(meta_cmd(), t0 + 1), _at(meta_stdout(), t0 + 1)])
    assert turn.prompt_since(str(p), t0) is False, "a slash command's bookkeeping rows are no prompt"
    write_rows(p, [_at(prompt("earlier"), t0 - 5), dict(prompt("afos"), timestamp=None)])
    assert turn.prompt_since(str(p), t0) is False, "a row without a time cannot be placed"
    write_rows(p, [_at(prompt("earlier"), t0 - 5), _at(prompt("afos"), t0 + 1)])
    assert turn.prompt_since(str(p), t0) is True, "the wake word went in"
    write_rows(p, [_at(reply("ok"), t0 - 5), _at(notice(), t0 + 2)])
    assert turn.prompt_since(str(p), t0) is True, "a harness notice is a turn the hook also runs on"
    row = prompt("x"); row["message"]["content"] = [{"type": "text", "text": "his line"}]
    write_rows(p, [_at(row, t0 + 0.5)])
    assert turn.prompt_since(str(p), t0) is True, "text blocks are a prompt too"
    assert turn.prompt_since(str(p), t0 + 1) is False, "and not before it"
    p.write_text("not json\n{\"type\":\"user\"}\n", encoding="utf-8")
    assert turn.prompt_since(str(p), t0) is False, "unreadable rows: nothing seen"


@pytest.mark.parametrize("name", sorted(OVER))
def test_the_turn_is_over_when_only_a_workflow_call_is_open_or_the_turn_ended(tmp_path, name):
    over, why = _lib().state(write_rows(tmp_path / "t.jsonl", OVER[name]))
    print(name, over, why)
    assert over is True and why, (name, over, why)


@pytest.mark.parametrize("name", sorted(MID))
def test_a_turn_in_flight_is_never_over(tmp_path, name):
    over, why = _lib().state(write_rows(tmp_path / "t.jsonl", MID[name]))
    print(name, over, why)
    assert over is False and why, (name, over, why)


def test_the_reasons_name_what_runs_and_nothing_readable_is_not_over(tmp_path):
    lib = _lib()
    assert "Bash" in lib.state(write_rows(tmp_path / "a.jsonl", MID_TOOL))[1]
    assert "Workflow" in lib.state(write_rows(tmp_path / "b.jsonl", WF_OPEN))[1]
    assert "queued" in lib.state(write_rows(tmp_path / "c.jsonl", WF_OPEN_QUEUED))[1]
    assert lib.state(write_rows(tmp_path / "d.jsonl", []))[0] is False
    assert lib.state(str(tmp_path / "missing.jsonl"))[0] is False
    assert lib.state(None)[0] is False


def test_the_cli_exits_0_only_when_the_turn_is_over(tmp_path):
    def run(*args):
        r = subprocess.run([sys.executable, "-I", str(LIB), *args], capture_output=True, text=True, timeout=30)
        return r.returncode, r.stdout.strip(), r.stderr.strip()
    rc, out, _ = run("over", write_rows(tmp_path / "o.jsonl", WF_OPEN))
    assert rc == 0 and out.startswith("over: ") and "Workflow" in out, (rc, out)
    rc, out, _ = run("over", write_rows(tmp_path / "m.jsonl", MID_TOOL))
    assert rc == 1 and out.startswith("mid-turn: ") and "Bash" in out, (rc, out)
    rc, out, _ = run("over", write_rows(tmp_path / "e.jsonl", []))
    assert rc == 1 and out.startswith("mid-turn: "), (rc, out)
    rc, out, err = run("over", str(tmp_path / "none.jsonl"))
    assert rc == 2 and out.startswith("unreadable: "), (rc, out, err)
    rc, _, err = run()
    assert rc == 2 and "over" in err, (rc, err)


PROBE = """#!/usr/bin/env bash
echo "$*" >> "$PROBE_LOG"
[ -f "$PROBE_SLEEP" ] && sleep "$(cat "$PROBE_SLEEP")"
cat "$PROBE_WORD"
"""


def _probe(tmp_path, monkeypatch, word="workflow"):
    """A stand-in for `remote-session-nudge.sh <pid> --probe`: logs its call, answers the word in probe.word."""
    p = tmp_path / "probe.sh"
    p.write_text(PROBE)
    p.chmod(p.stat().st_mode | stat.S_IEXEC)
    for k in ("LOG", "WORD", "SLEEP"):
        monkeypatch.setenv(f"PROBE_{k}", str(tmp_path / f"probe.{k.lower()}"))
    (tmp_path / "probe.word").write_text(word + "\n")
    return turn.TurnProbe(str(p))


def _probes(tmp_path):
    p = tmp_path / "probe.log"
    return p.read_text().splitlines() if p.exists() else []


def test_a_busy_status_reads_as_shell_only_when_the_transcript_and_the_drivers_probe_agree(tmp_path, monkeypatch):
    lib, probe = _lib(), _probe(tmp_path, monkeypatch)
    over, mid = write_rows(tmp_path / "over.jsonl", WF_OPEN), write_rows(tmp_path / "mid.jsonl", MID_TOOL)
    assert turn.effective("busy", 14, over, lib, probe) == "shell"
    assert _probes(tmp_path) == ["14 --probe"], "the driver was asked once, by pid, read-only"
    assert turn.effective("busy", 14, mid, lib, probe) == "busy" and len(_probes(tmp_path)) == 1, "mid-turn: the screen is not even read"
    (tmp_path / "probe.word").write_text("busy\n")
    assert turn.effective("busy", 14, over, lib, probe) == "busy", "a transcript at rest is not enough: the screen must show the workflow wait"
    for st in ("idle", "shell", "waiting", None, ""):
        assert turn.effective(st, 14, over, lib, probe) == st, st
    assert len(_probes(tmp_path)) == 2, "only a busy record is ever probed"


def test_without_the_lib_the_probe_or_an_answer_in_time_busy_stays_busy(tmp_path, monkeypatch):
    lib, probe = _lib(), _probe(tmp_path, monkeypatch)
    over = write_rows(tmp_path / "over.jsonl", WF_OPEN)
    assert turn.load_lib(str(tmp_path / "nowhere.py")) is None
    assert turn.load_lib(str(tmp_path / "probe.sh")) is None, "a file that is not the lib loads as nothing"
    assert turn.effective("busy", 14, over, None, probe) == "busy" and _probes(tmp_path) == [], "no lib: busy, no probe"
    assert turn.effective("busy", 14, None, lib, probe) == "busy", "no transcript: nothing to judge"
    assert turn.effective("busy", 14, over, lib, turn.TurnProbe(str(tmp_path / "missing.sh"))) == "busy"
    assert turn.effective("busy", 14, over, lib, None) == "busy"
    (tmp_path / "probe.sleep").write_text("3")
    probe.timeout = 0.3
    assert turn.effective("busy", 14, over, lib, probe) == "busy", "a probe that does not answer in time is no yes"


# CFG-1756 (the user 2026-12-24 19:1x: "in the real console this is recognizable, in afos console mode it looks too similar to
# idling"): the probe's `wait <json>` line before the status — what the screen says about the wait — travels with the status.
WAIT = {"kind": "workflow", "count": 1, "name": "nightly-sweep-1", "phase": 1, "phases": 2, "runtime": "55m50s", "tokens": "340.3k"}


def test_the_probe_hands_the_workflow_wait_with_the_status(tmp_path, monkeypatch):
    lib, probe = _lib(), _probe(tmp_path, monkeypatch, "wait " + json.dumps(WAIT) + "\nworkflow")
    over, mid = write_rows(tmp_path / "over.jsonl", WF_OPEN), write_rows(tmp_path / "mid.jsonl", MID_TOOL)
    assert probe.read(14) == ("workflow", WAIT)
    assert probe.status(14) == "workflow", "the status word is the last line, as before"
    assert turn.effective_wait("busy", 14, over, lib, probe) == ("shell", dict(WAIT, label="waiting on workflow nightly-sweep-1 · 1/2 · 55m50s"))
    assert turn.effective("busy", 14, over, lib, probe) == "shell", "the status word stays shell: nothing else changes"
    assert turn.effective_wait("busy", 14, mid, lib, probe) == ("busy", None), "mid-turn: no wait"
    for st in ("idle", "shell", "waiting"):
        assert turn.effective_wait(st, 14, over, lib, probe) == (st, None), st
    (tmp_path / "probe.word").write_text("workflow\n")
    bare = {"kind": "workflow", "label": "waiting on a workflow"}
    assert turn.effective_wait("busy", 14, over, lib, probe) == ("shell", bare), "an older driver: the kind alone"
    (tmp_path / "probe.word").write_text("wait {not json\nworkflow\n")
    assert turn.effective_wait("busy", 14, over, lib, probe) == ("shell", bare), "an unreadable wait line is no detail"
    (tmp_path / "probe.word").write_text("wait " + json.dumps(WAIT) + "\nbusy\n")
    assert turn.effective_wait("busy", 14, over, lib, probe) == ("busy", None), "a wait line with another status is ignored"


# CFG-1768: the probe's `deny <json>` line — Claude Code's auto-mode classifier refused a call during the turn (the console's
# indicator `bash blocked by auto mode · /permissions · Auto mode: [<reason>]`, read off the busy session's screen) — travels with
# the status as `read_all`; `read` keeps its (status, wait) shape for every older caller.
DENY = {"kind": "autodeny", "where": "turn", "tool": "bash", "reason": "Destructive or Unwanted Act…", "detail": None, "what": None,
        "line": "bash blocked by auto mode · /permissions · Auto mode: [Destructive or Unwanted Act…"}


def test_the_probe_hands_an_auto_mode_refusal_with_the_status(tmp_path, monkeypatch):
    probe = _probe(tmp_path, monkeypatch, "deny " + json.dumps(DENY) + "\nbusy")
    assert probe.read_all(14) == {"status": "busy", "wait": None, "deny": DENY}
    assert probe.read(14) == ("busy", None), "read: the old two, nothing else"
    assert probe.status(14) == "busy"
    (tmp_path / "probe.word").write_text("deny " + json.dumps(DENY) + "\nwait " + json.dumps(WAIT) + "\nworkflow\n")
    assert probe.read_all(14) == {"status": "workflow", "wait": WAIT, "deny": DENY}, "both lines, in any order, each its own"
    (tmp_path / "probe.word").write_text("deny {not json\nbusy\n")
    assert probe.read_all(14) == {"status": "busy", "wait": None, "deny": None}, "an unreadable deny line is no refusal"
    (tmp_path / "probe.word").write_text("deny " + json.dumps({"kind": "other"}) + "\nbusy\n")
    assert probe.read_all(14)["deny"] is None, "only an autodeny record"
    (tmp_path / "probe.word").write_text("idle\n")
    assert probe.read_all(14) == {"status": "idle", "wait": None, "deny": None}
    assert turn.TurnProbe(str(tmp_path / "missing.sh")).read_all(14) == {"status": None, "wait": None, "deny": None}
    # the light read AFOS's refusal line uses: `<pid> --probe --deny` (the record and the pane, no dialog guard, no transcript)
    (tmp_path / "probe.word").write_text("deny " + json.dumps(DENY) + "\nbusy\n")
    assert probe.deny(14) == DENY and _probes(tmp_path)[-1] == "14 --probe --deny"
    (tmp_path / "probe.word").write_text("busy\n")
    assert probe.deny(14) is None
    assert turn.TurnProbe(str(tmp_path / "missing.sh")).deny(14) is None
    assert turn.deny_label(DENY) == DENY["line"], "the label is the console's own row"
    assert turn.deny_label({"kind": "autodeny", "tool": "Bash", "reason": "Prompt Injection"}) == "Bash blocked by auto mode · /permissions · Auto mode: [Prompt Injection]"
    assert turn.deny_label(None) is None and turn.deny_label({"kind": "other"}) is None


def test_the_label_says_only_what_the_screen_showed():
    L = turn.wait_label
    assert L(WAIT) == "waiting on workflow nightly-sweep-1 · 1/2 · 55m50s"
    assert L({"kind": "workflow"}) == "waiting on a workflow"
    assert L({"kind": "workflow", "count": 3}) == "waiting on 3 workflows"
    assert L(dict(WAIT, count=2)) == "waiting on workflow nightly-sweep-1 (+1 more) · 1/2 · 55m50s"
    assert L(dict(WAIT, phase=None, runtime="4s")) == "waiting on workflow nightly-sweep-1 · 4s"
    assert L(dict(WAIT, name="x" * 200))[:40].startswith("waiting on workflow xxx") and len(L(dict(WAIT, name="x" * 200))) < 120, "a long name is cut"
    assert L(None) is None and L({"kind": "other"}) is None


def test_a_confidential_sessions_workflow_name_never_leaves_its_console():
    w = dict(WAIT, label=turn.wait_label(WAIT))
    assert turn.wait_shown(w, False) == w
    hid = turn.wait_shown(w, True)
    assert hid["name"] is None and hid["label"] == "waiting on a workflow · 1/2 · 55m50s" and "nightly-sweep" not in json.dumps(hid), hid
    assert turn.wait_shown(None, True) is None
