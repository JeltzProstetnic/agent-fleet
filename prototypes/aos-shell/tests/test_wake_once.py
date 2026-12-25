"""CFG-1765 — one wake per line (the user 2026-12-25 ~14:0x: "message doesnt go through to p0 for several seconds despite session
being 100% idle: … queued — idle, could not wake it: no confirmation within 8 s — the driver is still at work" and "why is "afos"
being injected into sessions without apparent reason???" — his console showed `❯ afos` three times, one answered "Nothing new
from you in AFOS this time").

What happened: the driver (remote-session-nudge.sh through fleet-session.sh nudge) took longer than the client's 8-s
NUDGE_TIMEOUT on a machine with hundreds of processes (rs_safety_check's /proc walks — tests/test-remote-session-nudge.sh 15);
AFOS recorded the wake as refused and woke the session again after NUDGE_GAP, while the first word was still on its way in. The
first wake typed `afos`, the hook drained the line; the later wakes found an empty outbox and cost a model turn each.

The rules here, against the server with the fake driver and fake sessions of test_dialog_round's shell (no real session):
  1. a wake whose verdict does not come in time is UNKNOWN, not refused — the word may well be on its way: the label says so,
     the line is not woken again before NUDGE_LATE_GAP (30 s), and the driver's late verdict settles it;
  2. after that gap the acks are synced first; a line still undelivered is woken again ONLY when its session's transcript shows
     no prompt since the wake — a prompt there means the word (or his own line) went in and the hook had its step;
  3. a second line for a session whose wake is in flight or unknown does not start a second driver — the hook's next drain takes
     every line of the outbox;
  4. a bare wake word at an empty outbox is blocked by the session's own hook (afos-lines.sh): no model turn.
"""
import json
import os
import stat
import subprocess
import time
from datetime import datetime, timezone

import pytest

from aos import fleet
from test_dialog_round import _get, _post, shell  # noqa: F401 — the fixture
from test_mailbox_server import HOOK, _busy, _hook, _idle, _nudges, _outbox, _view
from test_send_timeout import _rows, _until

SLOW_NUDGE_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  nudge) echo "$(date +%s.%N) $2 $4" >> "$STUB/nudges"
         [ -f "$STUB/nudge.sleep" ] && sleep "$(cat "$STUB/nudge.sleep")"   # the driver at work past the client's wait
         if [ -f "$STUB/nudge.rc" ]; then echo "remote-session: $(cat "$STUB/nudge.why")" >&2; exit "$(cat "$STUB/nudge.rc")"; fi
         if [ -f "$STUB/nudge.hook" ]; then   # the woken session's UserPromptSubmit: the REAL hook drains the outbox
            python3 -c 'import json,sys; print(json.dumps({"session_id":"waity","transcript_path":sys.argv[1],"cwd":"/w","permission_mode":"auto","hook_event_name":"UserPromptSubmit","prompt":"afos","session_title":"waity"}))' "$STUB/waity.jsonl" \\
              | HOME="$STUB" AFD_MSG_DIR="$STUB/.afd-msgs" bash "$(cat "$STUB/nudge.hook")" > "$STUB/hook.out" 2>&1
         fi
         echo "woke pid 14 with 'afos' (2 writes, no clear)" ;;
  send) echo "$3" >> "$STUB/done"; echo "typed" ;;
  *) exit 2 ;;
esac
"""


def _slow_stub(sh, sleep, hook, rc=None, why=None):
    """The fake driver whose nudge sleeps `sleep` s before it answers — past the client's NUDGE_TIMEOUT when the test sets that
    shorter — and then, with `hook`, runs the real hook as the woken session would (the ack comes AFTER the timeout)."""
    script = sh["tmp"] / "fs.sh"
    script.write_text(SLOW_NUDGE_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    for f in ("nudge.hook", "nudge.rc", "nudge.why", "nudges", "nudge.sleep"):
        (sh["tmp"] / f).unlink(missing_ok=True)
    (sh["tmp"] / "nudge.sleep").write_text(str(sleep))
    if hook:
        (sh["tmp"] / "nudge.hook").write_text(str(HOOK))
    if rc is not None:
        (sh["tmp"] / "nudge.rc").write_text(str(rc))
        (sh["tmp"] / "nudge.why").write_text(why or "not woken")
    _busy(sh)


def _iso(t):
    return datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.") + f"{int((t % 1) * 1000):03d}Z"


def _prompt_row(path, text="afos", at=None):
    """A prompt row in the fake session's transcript, timestamped now: the word (or his line) went in."""
    with open(path, "a", encoding="utf-8") as fh:
        fh.write(json.dumps({"type": "user", "uuid": "u-wake", "timestamp": _iso(at or time.time()),
                             "message": {"role": "user", "content": text}}) + "\n")


def _send_rows(sh, send):
    return [(x["result"], x["why"], x.get("late")) for x in _rows(sh) if x.get("send") == send]


def test_a_wake_whose_verdict_is_late_is_unknown_and_never_repeated_once_the_hook_acks(shell, monkeypatch):
    """Rule 1 — the user's case: the driver outlives the wait but DOES type the word; the hook drains the line a moment later.
    The line is never woken again: not within the late gap, not after it (delivered), and the late verdict is logged."""
    base, app = shell["base"], shell["app"]
    monkeypatch.setattr(fleet.FleetClient, "NUDGE_TIMEOUT", 0.4)
    _slow_stub(shell, sleep=1.2, hook=True)
    _idle(shell)
    t0 = time.monotonic()
    r = _post(base + "/api/session/waity/send", {"text": "slow driver, the word still goes in", "send": "pg-late"})
    ms = (time.monotonic() - t0) * 1000
    print(f"late wake: POST → {r['label']} in {ms:.0f} ms")
    assert r["ok"] is False and r["why"] == "queued" and 300 < ms < 3000, (r, ms)
    assert "could not wake" not in r["label"] and "late" in r["label"] and "woken" in r["label"], r["label"]
    assert len(_nudges(shell)) == 1
    app.NUDGE_GAP = 0   # the old rule would wake again on the next poll
    for _ in range(3):
        _view(base, "waity")
    assert len(_nudges(shell)) == 1, "within the late gap no second wake, whatever NUDGE_GAP says"
    v = _until(lambda: (lambda v: v if v["sends"][0]["state"] == "delivered" else None)(_view(base, "waity")), 6)
    assert v and v["sends"][0]["state"] == "delivered", v and v["sends"]
    app.NUDGE_LATE_GAP = 0
    for _ in range(3):
        _view(base, "waity")
    assert len(_nudges(shell)) == 1, "delivered: never woken again"
    assert _outbox(shell) == ["00000001.pg-late.delivered"] or _outbox(shell)[0].endswith(".pg-late.delivered"), _outbox(shell)
    rows = _until(lambda: (lambda r: r if ("nudged", None, True) in r else None)(_send_rows(shell, "pg-late")), 6)
    assert rows and rows[:2] == [("queued", "idle", None), ("nudge-unknown", "timeout", None)], rows
    assert ("delivered", None, True) in rows and ("nudged", None, True) in rows, rows


def test_a_late_wake_with_no_ack_and_no_prompt_since_is_woken_once_more_after_the_late_gap(shell, monkeypatch):
    """Rule 2a: the driver never answers and nothing went in (no prompt in the transcript since the wake): after NUDGE_LATE_GAP the
    line is woken again — once, counted, bounded by NUDGE_MAX like every wake."""
    base, app = shell["base"], shell["app"]
    monkeypatch.setattr(fleet.FleetClient, "NUDGE_TIMEOUT", 0.3)
    _slow_stub(shell, sleep=6, hook=False)   # at work through the whole test; no hook ever drains
    _idle(shell)
    r = _post(base + "/api/session/waity/send", {"text": "lost word", "send": "pg-lost"})
    assert r["why"] == "queued" and "late" in r["label"] and len(_nudges(shell)) == 1, (r, _nudges(shell))
    app.NUDGE_GAP = 0
    _view(base, "waity")
    assert len(_nudges(shell)) == 1, "before the late gap: no second wake"
    app.NUDGE_LATE_GAP = 0.5
    time.sleep(0.6)
    v = _view(base, "waity")
    assert len(_nudges(shell)) == 2, "the late gap over, no prompt since the wake: woken again"
    assert v["sends"][0]["state"] == "queued" and "woken (2×)" in v["sends"][0]["label"], v["sends"]
    _view(base, "waity")
    assert len(_nudges(shell)) == 2, "the second wake is late too: again no third before its own late gap"
    time.sleep(0.6)
    for _ in range(4):
        _view(base, "waity")
    assert len(_nudges(shell)) == 3, "NUDGE_MAX bounds the attempts"
    assert _view(base, "waity")["sends"][0]["label"].startswith("queued — woken 3 times and not read")


def test_a_late_wake_whose_prompt_shows_in_the_transcript_counts_as_taken_and_is_not_repeated(shell, monkeypatch):
    """Rule 2b: the driver never answers in time, the hook left no ack, but the transcript holds a prompt since the wake — the word
    went in (the hook had its step: it is not deployed, or it is mid-way). The wake counts, the line is not woken again now."""
    base, app = shell["base"], shell["app"]
    monkeypatch.setattr(fleet.FleetClient, "NUDGE_TIMEOUT", 0.3)
    _slow_stub(shell, sleep=6, hook=False)
    _idle(shell)
    r = _post(base + "/api/session/waity/send", {"text": "taken late", "send": "pg-taken"})
    assert r["why"] == "queued" and len(_nudges(shell)) == 1, r
    _prompt_row(shell["trs"][14])   # the word went in after the client stopped waiting
    app.NUDGE_LATE_GAP = 0.3
    time.sleep(0.4)
    for _ in range(3):
        v = _view(base, "waity")
    assert len(_nudges(shell)) == 1, "a prompt since the wake: not woken again"
    assert v["sends"][0]["label"] == "queued — idle, woken (1×), waiting for its hook", v["sends"]
    assert ("nudge-taken", None, True) in _send_rows(shell, "pg-taken"), _send_rows(shell, "pg-taken")


def test_a_second_line_while_a_wake_is_in_flight_or_unknown_starts_no_second_driver(shell, monkeypatch):
    """Rule 3: the hook's next drain takes every line of the outbox, so one wake per session suffices; the second line says it
    waits behind the first."""
    base, app = shell["base"], shell["app"]
    monkeypatch.setattr(fleet.FleetClient, "NUDGE_TIMEOUT", 0.3)
    _slow_stub(shell, sleep=6, hook=False)
    _idle(shell)
    r1 = _post(base + "/api/session/waity/send", {"text": "first", "send": "pg-w1"})
    r2 = _post(base + "/api/session/waity/send", {"text": "second", "send": "pg-w2"})
    assert len(_nudges(shell)) == 1, "one driver run for two lines"
    assert r1["why"] == "queued" and r2["why"] == "queued" and r2["label"] == "queued — idle, waking it, 1 ahead", (r1, r2)
    app.NUDGE_GAP = 0
    _view(base, "waity")
    assert len(_nudges(shell)) == 1
    assert [x.split(".")[1] for x in _outbox(shell)] == ["pg-w1", "pg-w2"]


def test_a_refused_wake_is_still_refused_at_once_and_woken_again_after_nudge_gap(shell, monkeypatch):
    """What CFG-1705 S4 settled stays: a driver that answers a refusal in time (the box not empty) is no unknown — the label says
    why, the next poll after NUDGE_GAP tries again."""
    base, app = shell["base"], shell["app"]
    monkeypatch.setattr(fleet.FleetClient, "NUDGE_TIMEOUT", 2)
    _slow_stub(shell, sleep=0, hook=False, rc=3, why="not woken: pid 14's input box is not empty — the line waits in its outbox until the box is clear")
    _idle(shell)
    r = _post(base + "/api/session/waity/send", {"text": "later", "send": "pg-ref"})
    assert r["label"].startswith("queued — idle, could not wake it: pid 14's input box is not empty"), r
    app.NUDGE_GAP = 0
    _view(base, "waity")
    assert len(_nudges(shell)) == 2, "a refusal in time keeps the old rhythm"


def test_the_fleet_client_hands_the_late_nudge_verdict_back(tmp_path):
    """fleet.FleetClient.nudge(ordered, late=…): a driver past NUDGE_TIMEOUT answers `timeout` at once and is never killed; its
    verdict reaches `late` when it ends (CFG-1379's shape for sends, now for the wake too)."""
    script = tmp_path / "fs.sh"
    script.write_text("#!/usr/bin/env bash\n[ \"$1\" = nudge ] || exit 2\nsleep 0.8\necho woke\n")
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    c = fleet.FleetClient(str(script), "waity")
    c.NUDGE_TIMEOUT = 0.2
    got = []
    t0 = time.monotonic()
    v = c.nudge("his words", late=got.append)
    assert v["why"] == "timeout" and v["ok"] is False and time.monotonic() - t0 < 0.7, v
    assert _until(lambda: got, 4) and got[0] == {"ok": True, "why": None, "rc": 0, "detail": ""}, got
    c.NUDGE_TIMEOUT = 3
    assert c.nudge("again") == {"ok": True, "why": None, "rc": 0, "detail": ""}, "without `late` it answers as before"


def test_a_line_queued_busy_is_woken_within_seconds_of_the_turns_end_without_a_page_poll(shell):
    """Measured 2026-12-25 (the coordinator): a line for the busy cfg session, queued 14:24:43, was delivered 14:41:56 — its turn had
    ended ~14:36 with only background agents left (record "shell"), and nothing looked at the outbox until the hook's next tool
    step: mail_poll ran on page polls alone. The server's own mail tick wakes it, page or no page: one tick once the record says
    shell, and the ticker thread does it by itself within a few MAIL_TICKs."""
    base, app = shell["base"], shell["app"]
    from test_mailbox_server import _nudge_stub
    _nudge_stub(shell)   # the real hook drains at the wake; the record says busy (the list) — a turn in flight
    r = _post(base + "/api/session/waity/send", {"text": "while it works", "send": "pg-turn"})
    assert r["why"] == "queued" and r["label"] == "queued — busy" and _nudges(shell) == [], r
    app.mail_tick()
    assert _nudges(shell) == [], "still busy: a tick wakes nothing"
    assert app.mailbox.pending_projects() == ["waity"]
    _idle(shell, status="shell")   # the turn ended; background agents run on — no page polls
    app.mail_tick()
    assert len(_nudges(shell)) == 1, "the tick woke it the moment the record said shell"
    v = _view(base, "waity")
    assert [(s["id"], s["state"]) for s in v["sends"]] == [("pg-turn", "delivered")], v["sends"]
    assert app.mailbox.pending_projects() == []
    # the thread: a second line while busy again (the record says busy: a new turn), then the turn ends — woken by the ticker alone
    _idle(shell, status="busy")
    r = _post(base + "/api/session/waity/send", {"text": "and again", "send": "pg-turn2"})
    assert r["label"] == "queued — busy" and len(_nudges(shell)) == 1, r
    app.MAIL_TICK = 0.2
    app.start_mail_tick()
    try:
        time.sleep(0.5)
        assert len(_nudges(shell)) == 1, "busy: the ticker wakes nothing"
        _idle(shell, status="shell")
        assert _until(lambda: len(_nudges(shell)) == 2, 5), "the ticker woke it within seconds of the turn's end, no page involved"
        assert _until(lambda: not app.mailbox.pending_projects(), 5), "and the ack was read"
    finally:
        app._mail_stop.set()
    rows = [(x["result"], x["why"]) for x in _rows(shell) if x.get("send") == "pg-turn2"]
    assert rows == [("queued", "busy"), ("nudged", None), ("delivered", None)], rows


def test_the_mail_ticker_runs_on_the_live_shell_only_and_reads_nothing_without_lines(shell, monkeypatch):
    """No thread in a test shell (cfg.platform unset); a tick with nothing queued runs no list and touches no session."""
    app = shell["app"]
    assert not app._mail_stop.is_set() and app.MAIL_TICK == 3
    from test_send_timeout import _calls_of
    before = len(_calls_of(shell))
    app.mail_tick()
    assert app.mailbox.pending_projects() == [] and len(_calls_of(shell)) == before, "nothing waiting: the driver is not even listed"


def test_a_bare_wake_word_at_an_empty_outbox_is_blocked_by_the_sessions_hook(shell):
    """Rule 4: the session's own UserPromptSubmit hook blocks the stray word — Claude Code erases the prompt, the one-line reason
    goes to the console, the model never sees a turn (the "Nothing new from you in AFOS this time" reply is gone)."""
    (shell["tmp"] / ".afd-msgs" / ".lines" / "waity").mkdir(parents=True, exist_ok=True)
    os.chmod(shell["tmp"] / ".afd-msgs" / ".lines", 0o700)
    os.chmod(shell["tmp"] / ".afd-msgs" / ".lines" / "waity", 0o700)
    h = _hook(shell, event="UserPromptSubmit")
    assert h.blocked is True and h.ctx == "", (h.stdout, h.stderr)
    d = json.loads(h.stdout)
    assert d["decision"] == "block" and "afos" in d["reason"] and "\n" not in d["reason"].strip(), d
    assert "hookSpecificOutput" not in d, "nothing for the model"
