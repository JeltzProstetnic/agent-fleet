"""CFG-1218: a Coordinator waiting at a question is not "not running", and its question card shows at once.

The DEV 2026-12-03: "i just typed it into the agenticos session but it sayd coordinator session not running because you are
hanging in this question dialog whcih had not shown up on the agenticos web until much later".

The stub answers like the real scripts do. The refusals are the scripts' own words: remote-session-submit-lib.sh:225
(`refused: pid N shows a dialog (…)`, exit 3) and :263 (`a dialog came up after the text was typed`, exit 4), passed on
by fleet-session.sh:121-125 (pass_through) with the same exit code; "not running" is remote-session-lib.sh:192
(`no live claude session has project '…'`, exit 2). Nothing here reaches a real session.
"""
import json
import stat
import threading
import urllib.request

import pytest

import server
from aos import dialog, transcript
from aos.fleet import FleetClient

DIALOG_REFUSAL = ("fleet-session: refused: pid 11 shows a dialog (an unanswered AskUserQuestion in its transcript), "
                  "whose selector acts on single keys — nothing typed")
CAME_UP = ("fleet-session: typed but NOT submitted into pid 11: a dialog came up after the text was typed (record "
           "status waiting), Enter not pressed; our text was cleared from its input line (Ctrl+K, Ctrl+U, a few keys "
           "per write). Read its transcript (/x.jsonl) before sending again — never resend blind — not retyped")
NOT_RUNNING = "fleet-session: no live claude session has project 'cfg-agent-fleet'"
GATE = "fleet-session: refused by the typing gate: not an active care shift and no --ordered words"
QUESTION = ("pid {pid} shows an AskUserQuestion — 2 options, the cursor on 1:\n  1. Yes\n  2. No\n  the question: Ship it?\n"
            "answer with: remote-session.sh {pid} answer <one number> | answer text \"<line>\" (x)\n")

STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "the old reply" ;;
  send) if [ -f "$STUB/send.rc" ]; then cat "$STUB/send.err" >&2; exit "$(cat "$STUB/send.rc")"; fi; echo "sent to $2" ;;
  start) echo ok ;;
  [0-9]*) case "$2" in
       dialog) [ -f "$STUB/dialog-$1.txt" ] || { echo "remote-session: pid $1 shows no dialog with options on its screen" >&2; exit 1; }
               cat "$STUB/dialog-$1.txt" ;;
       *) echo ok ;;
     esac ;;
  *) exit 2 ;;
esac
"""


def _stub(tmp_path, monkeypatch):
    script = tmp_path / "fs.sh"
    script.write_text(STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("STUB", str(tmp_path))
    return script


def refuse(tmp, rc, err):
    (tmp / "send.rc").write_text(str(rc))
    (tmp / "send.err").write_text(err + "\n")


def calls(tmp):
    p = tmp / "calls.log"
    return [l.rstrip("\x1f").split("\x1f") for l in p.read_text().splitlines()] if p.exists() else []


def write_transcript(path, ask=False, answered=False):
    lines = [{"type": "user", "message": {"content": "plan the week"}},
             {"type": "assistant", "message": {"content": [{"type": "text", "text": "One question first."}]}}]
    if ask:
        lines.append({"type": "assistant", "message": {"content": [
            {"type": "tool_use", "id": "toolu_q1", "name": "AskUserQuestion", "input": {"questions": [{"question": "Ship it?"}]}}]}})
    if answered:
        lines.append({"type": "user", "message": {"content": [
            {"type": "tool_result", "tool_use_id": "toolu_q1", "content": "Yes"}]}})
    path.write_text("\n".join(json.dumps(l) for l in lines) + "\n")


# ---- the refusal, told apart ----
def test_deliver_tells_a_dialog_from_a_session_that_is_not_running(tmp_path, monkeypatch):
    c = FleetClient(str(_stub(tmp_path, monkeypatch)), "cfg-agent-fleet")
    assert c.deliver("plan the week")["ok"] is True
    seen = {}
    for name, rc, err in (("dialog", 3, DIALOG_REFUSAL), ("came-up", 4, CAME_UP), ("not-running", 2, NOT_RUNNING),
                          ("gate", 3, GATE)):
        refuse(tmp_path, rc, err)
        r = c.deliver("plan the week")
        seen[name] = (r["ok"], r["why"], r["rc"])
        assert c.send("plan the week") is False, f"{name}: send() answered True for exit {rc}"
    assert seen == {"dialog": (False, "dialog", 3), "came-up": (False, "dialog", 4),
                    "not-running": (False, "not-running", 2), "gate": (False, "other", 3)}, f"measured: {seen}"
    assert c.deliver("x")["detail"] == GATE[len("fleet-session: "):]


def test_deliver_without_a_script_is_other_not_a_dialog(tmp_path):
    r = FleetClient(str(tmp_path / "nope.sh"), "cfg-agent-fleet").deliver("x")
    assert (r["ok"], r["why"]) == (False, "other") and "not found" in r["detail"], f"measured: {r}"


# ---- an open AskUserQuestion in a transcript ----
def test_ask_pending_reads_the_transcript_tail(tmp_path):
    t = tmp_path / "t.jsonl"
    write_transcript(t)
    assert dialog.ask_pending(str(t)) is False
    write_transcript(t, ask=True)
    assert dialog.ask_pending(str(t)) is True
    write_transcript(t, ask=True, answered=True)
    assert dialog.ask_pending(str(t)) is False
    t.write_text(json.dumps({"type": "assistant", "message": {"content": [
        {"type": "tool_use", "id": "toolu_b", "name": "Bash", "input": {"command": "sleep 9"}}]}}) + "\n")
    assert dialog.ask_pending(str(t)) is False, "a running Bash call is not a question"
    assert dialog.ask_pending(str(tmp_path / "missing.jsonl")) is False and dialog.ask_pending(None) is False


def test_session_record_reads_the_status_now(tmp_path):
    proc, cc = tmp_path / "proc" / "42", tmp_path / "cc"
    proc.mkdir(parents=True)
    (proc / "environ").write_bytes(b"A=1\0CLAUDE_CONFIG_DIR=" + str(cc).encode() + b"\0")
    (cc / "sessions").mkdir(parents=True)
    (cc / "sessions" / "42.json").write_text(json.dumps({"pid": 42, "status": "waiting", "sessionId": "s1"}))
    rec = transcript.session_record(42, proc_dir=str(tmp_path / "proc"), default_cc=str(tmp_path / "other"))
    assert rec["status"] == "waiting" and rec["sessionId"] == "s1"
    assert transcript.session_record(43, proc_dir=str(tmp_path / "proc"), default_cc=str(cc)) is None


# ---- the server ----
@pytest.fixture
def shell(tmp_path, monkeypatch):
    script = _stub(tmp_path, monkeypatch)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: busy, pid 11, context 40 %\nwaity: idle, pid 14, context 30 %\n")
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| waity | P2 | — | `~/w` | x | w | code | active | n |\n")
    trs = {11: tmp_path / "coord.jsonl", 14: tmp_path / "waity.jsonl"}
    for t in trs.values():
        write_transcript(t)
    records = {}
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "transcript_for", lambda pid: str(trs[pid]) if pid in trs else None)
    monkeypatch.setattr(app, "session_record", lambda pid: records.get(pid), raising=False)   # never the host's /proc
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{httpd.server_address[1]}", tmp_path, trs, records
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


def test_chat_at_a_question_is_held_for_its_answer(shell):
    """CFG-1471 (the user 2026-12-12: "can message queue be stopped from sending text while a question is waiting … and only send
    the text right after"): a line typed while the Coordinator waits at a question is HELD by the queue (aos/sends.py
    hold_question) and goes in by itself once the question is answered — never typed into the dialog, never refused, no reply
    (the queue entry says so). Before CFG-1471 the driver's refusal came back as a reply naming the question card."""
    base, tmp, trs, _ = shell
    write_transcript(trs[11], ask=True)            # the console shows the question; the record still says busy
    (tmp / "dialog-11.txt").write_text(QUESTION.format(pid=11))
    refuse(tmp, 3, DIALOG_REFUSAL)
    r = _post(base + "/api/chat", {"text": "move the dentist to friday"})
    assert r["ok"] is False and r["why"] == "held" and r["hold"] == "question", r
    assert "pending" not in r and not r.get("reply") and "error" not in r, f"held, never refused: {r}"
    s = _get(base + "/api/session/cfg-agent-fleet")
    assert s["dialog"] and s["dialog"]["question"] == "Ship it?", f"the next /api/session answer: dialog={s['dialog']!r}"


def test_chat_line_typed_behind_a_dialog_says_so(shell):
    base, tmp, _, _ = shell
    refuse(tmp, 4, CAME_UP)
    r = _post(base + "/api/chat", {"text": "move the dentist to friday"})
    assert "waiting for your answer to a question" in r["reply"] and "typed but not entered" in r["reply"], f"reply: {r['reply']!r}"


def test_chat_when_the_coordinator_is_not_running_keeps_todays_message(shell):
    base, tmp, _, _ = shell
    refuse(tmp, 2, NOT_RUNNING)
    r = _post(base + "/api/chat", {"text": "move the dentist to friday"})
    assert r["reply"] == ("The Coordinator session (cfg-agent-fleet) is not running, so nobody can answer yet. "
                          "Start it with: af cfg-agent-fleet"), f"reply: {r['reply']!r}"


def test_chat_other_refusal_names_the_reason_not_not_running(shell):
    base, tmp, _, _ = shell
    refuse(tmp, 3, GATE)
    r = _post(base + "/api/chat", {"text": "move the dentist to friday"})
    assert "not running" not in r["reply"] and "typing gate" in r["reply"], f"reply: {r['reply']!r}"


def test_tab_send_at_a_question_says_why(shell):
    base, tmp, _, _ = shell
    refuse(tmp, 3, DIALOG_REFUSAL.replace("pid 11", "pid 14"))
    r = _post(base + "/api/session/waity/send", {"text": "go on"})
    # CFG-1457 hold: a refused line names its send, so "send again" can say which line it is (as `again`)
    assert set(r) == {"ok", "why", "send"} and (r["ok"], r["why"]) == (False, "dialog") and isinstance(r["send"], int), r


def test_question_in_the_transcript_shows_while_the_record_says_busy(shell):
    base, tmp, trs, _ = shell
    (tmp / "dialog-11.txt").write_text(QUESTION.format(pid=11))
    assert _get(base + "/api/session/cfg-agent-fleet")["dialog"] is None
    write_transcript(trs[11], ask=True)
    s = _get(base + "/api/session/cfg-agent-fleet")
    assert s["dialog"] and s["dialog"]["question"] == "Ship it?", f"list says busy, transcript asks: dialog={s['dialog']!r}"
    assert s["live"]["status"] == "waiting", f"status shown: {s['live']['status']}"
    write_transcript(trs[11], ask=True, answered=True)
    assert _get(base + "/api/session/cfg-agent-fleet")["dialog"] is None, "an answered question still shows"


def test_record_turning_waiting_shows_the_card_in_the_next_answer_without_a_new_list(shell):
    base, tmp, _, records = shell
    (tmp / "dialog-14.txt").write_text(QUESTION.format(pid=14))
    assert _get(base + "/api/session/waity")["dialog"] is None           # the list (idle) is cached now
    records[14] = {"pid": 14, "status": "waiting", "sessionId": "s"}
    s = _get(base + "/api/session/waity")
    assert s["dialog"] and s["dialog"]["question"] == "Ship it?", f"next answer after the record turned waiting: {s['dialog']!r}"
    _get(base + "/api/session/waity")
    lists = sum(1 for c in calls(tmp) if c[:1] == ["list"])
    reads = sum(1 for c in calls(tmp) if c[:2] == ["14", "dialog"])
    assert (lists, reads) == (1, 1), f"3 answers within {server.DIALOG_TTL} s ran list {lists}x and dialog {reads}x"


def test_a_screen_read_question_is_shown_read_only_and_a_pick_is_refused_and_drops_the_cache(shell):
    """CFG-1503: an AskUserQuestion read from the screen is Claude Code's own picker — shown (`ask-console`), never typed into;
    the pick is refused with `console` and the cached dialog is dropped all the same (the next read is fresh)."""
    base, tmp, _, records = shell
    records[14] = {"pid": 14, "status": "waiting", "sessionId": "s"}
    (tmp / "dialog-14.txt").write_text(QUESTION.format(pid=14))
    d = _get(base + "/api/session/waity")["dialog"]
    assert d["question"] == "Ship it?" and d["kind"] == "ask-console" and d["questions"][0]["options"][0]["label"] == "Yes", d
    r = _post(base + "/api/session/waity/answer", {"picks": [1]})
    assert r["ok"] is False and r["why"] == "console" and "console" in r["error"], r
    assert not any(c[:2] == ["14", "answer"] for c in calls(tmp)), f"typed into the picker: {calls(tmp)}"
    (tmp / "dialog-14.txt").write_text(QUESTION.format(pid=14).replace("Ship it?", "And deploy?"))
    s = _get(base + "/api/session/waity")
    assert s["dialog"]["question"] == "And deploy?", f"after the refused pick the old card still shows: {s['dialog']!r}"


def test_a_question_that_cannot_be_read_still_shows_a_card(shell):
    base, _, trs, _ = shell
    write_transcript(trs[11], ask=True)                                  # no dialog-11.txt: the screen read fails
    s = _get(base + "/api/session/cfg-agent-fleet")
    assert s["dialog"] and s["dialog"]["kind"] == "console-only", f"dialog={s['dialog']!r}"


def test_a_delivered_line_never_releases_lines_held_for_a_question_cfg_1705(tmp_path, monkeypatch):
    """CFG-1705 (the user 2026-12-23 14:45: "messages pile up in the queue still for a long time, then sudednly get sent mid
    question.answering and dropping my half written custom answers"): server._after_send released EVERY held line of a project
    whenever any line to it was delivered — a late 'delivered' verdict of an older timed-out send included — so the lines held for
    the question (CFG-1471) went in while it was open, and the first one answered it as a console line. A delivery releases only
    the lines held behind a refused line; the ones held for a question wait for the question (pump_held)."""
    script = _stub(tmp_path, monkeypatch)
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script))
    app = server.make_server(cfg).RequestHandlerClass.app
    typed = []
    monkeypatch.setattr(app, "_send_next", lambda project: typed.append(project))
    held = app.sends.hold_question("waity", "my line for after the question")
    other = app.sends.open("waity", "an older line, delivered late")
    app._after_send("waity", {"ok": True}, other)
    assert app.sends.question_held("waity"), "the line held for the question is still held"
    assert app.sends.blocker("waity") == "question", app.sends.blocker("waity")
    assert held and typed == ["waity"], "the queue moves on (the next QUEUED line), the held one stays"
