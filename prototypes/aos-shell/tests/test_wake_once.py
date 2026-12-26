"""CFG-1765 → CFG-1768 — one driver run per line, and his line typed WHOLE (the user 2026-12-25 ~14:0x: "message doesnt go through
to p0 for several seconds despite session being 100% idle …" and "why is "afos" being injected into sessions without apparent
reason???"; 16:3x: "more refusals in a project despite my explicit orders. afos commands must be on same level as direct console
commands").

What happened (CFG-1765): the driver outlived the client's 8-s NUDGE_TIMEOUT; AFOS called the wake refused and typed the word again
while the first was on its way in. Then (CFG-1768) the word itself was the problem: his line reached the model as hook text under
a one-word prompt, and Claude Code's auto-mode classifier refused what he had ordered. A FREE session now gets his whole line typed
as its prompt (`nudge --line`), and the rules that CFG-1765 settled for the word hold for the typing — against the server with the
fake driver and fake sessions of test_dialog_round's shell (no real session):
  1. a typing whose verdict does not come in time is UNKNOWN, not refused — the line may well be on its way in: the label says
     "typing", no outbox file is written, no second driver runs before the verdict; the driver's late verdict settles it (ok →
     delivered; a late refusal → the line goes into the outbox and the next poll types it);
  2. a second line for a session whose typing is in flight or unknown starts no second driver — it waits in the outbox and the
     poll types it once the first has settled;
  3. a refusal in time keeps the old rhythm: the label says why, the next poll after NUDGE_GAP tries again;
  4. a bare wake word at an empty outbox is still blocked by the session's own hook (afos-lines.sh): no model turn.
"""
import json
import os
import stat
import time

from aos import fleet
from test_dialog_round import _get, _post, shell  # noqa: F401 — the fixture
from test_mailbox_server import NOT_TYPED_BOX, _busy, _hook, _idle, _nudges, _outbox, _typed, _view
from test_send_timeout import _rows, _until

SLOW_NUDGE_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  nudge) echo "$(date +%s.%N) $2 $4" >> "$STUB/nudges"
         [ -f "$STUB/nudge.sleep" ] && sleep "$(cat "$STUB/nudge.sleep")"   # the driver at work past the client's wait
         if [ -f "$STUB/nudge.rc" ]; then echo "remote-session: $(cat "$STUB/nudge.why")" >&2; exit "$(cat "$STUB/nudge.rc")"; fi
         if [ "$5" = --line ]; then   # CFG-1768: his whole line typed as the prompt — Claude Code records it as his user row
            echo "$6" >> "$STUB/typed"
            python3 -c 'import json,sys,datetime,random; print(json.dumps({"type":"user","uuid":"typed-%06d"%random.randrange(10**6),"timestamp":datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z"),"message":{"role":"user","content":sys.argv[1]},"origin":{"kind":"human"}}))' "$6" >> "$STUB/waity.jsonl"
            echo "typed the line into pid 14 ($(printf %s "$6" | wc -c) chars, 2 writes, no clear)"; exit 0
         fi
         echo "woke pid 14 with 'afos' (2 writes, no clear)" ;;
  send) echo "$3" >> "$STUB/done"; echo "typed" ;;
  *) exit 2 ;;
esac
"""


def _slow_stub(sh, sleep, rc=None, why=None):
    script = sh["tmp"] / "fs.sh"
    script.write_text(SLOW_NUDGE_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    for f in ("nudge.rc", "nudge.why", "nudges", "nudge.sleep", "typed"):
        (sh["tmp"] / f).unlink(missing_ok=True)
    if sleep:
        (sh["tmp"] / "nudge.sleep").write_text(str(sleep))
    if rc is not None:
        (sh["tmp"] / "nudge.rc").write_text(str(rc))
        (sh["tmp"] / "nudge.why").write_text(why or "not typed")
    _busy(sh)


def _send_rows(sh, send):
    return [(x["result"], x["why"], x.get("late")) for x in _rows(sh) if x.get("send") == send]


def test_a_typing_whose_verdict_is_late_is_unknown_not_refused_and_the_late_verdict_delivers_it(shell, monkeypatch):
    """Rule 1 — the user's case: the driver outlives the wait but DOES type the line. No second driver runs — not on the next poll,
    whatever NUDGE_GAP says — and nothing is written into the outbox (a file there would reach the model as hook text at the prompt
    the typed line itself gives it: the line twice). The late verdict settles it as delivered and is logged late."""
    base, app = shell["base"], shell["app"]
    monkeypatch.setattr(fleet.FleetClient, "NUDGE_TIMEOUT", 0.4)
    _slow_stub(shell, sleep=1.2)
    _idle(shell)
    t0 = time.monotonic()
    r = _post(base + "/api/session/waity/send", {"text": "slow driver, the line still goes in", "send": "pg-late"})
    ms = (time.monotonic() - t0) * 1000
    print(f"late typing: POST → {r} in {ms:.0f} ms")
    assert r["ok"] is False and r["why"] == "timeout" and 300 < ms < 3000, (r, ms)
    assert r["label"] == "typing the line into its console" and r["send"] == "pg-late", r
    assert len(_nudges(shell)) == 1 and _outbox(shell) == [], (_nudges(shell), _outbox(shell))
    app.NUDGE_GAP = 0
    for _ in range(3):
        v = _view(base, "waity")
    assert len(_nudges(shell)) == 1 and v["sends"][0]["state"] == "typing", "before the verdict: no second driver, the line is typing"
    v = _until(lambda: (lambda v: v if v["sends"][0]["state"] == "delivered" else None)(_view(base, "waity")), 6)
    assert v and v["sends"][0]["state"] == "delivered" and _typed(shell) == ["slow driver, the line still goes in"], v and v["sends"]
    for _ in range(3):
        _view(base, "waity")
    assert len(_nudges(shell)) == 1 and _outbox(shell) == [], "delivered: never typed again, never a file"
    assert "slow driver, the line still goes in" in [m["text"] for m in v["messages"] if (m.get("role") or m.get("kind")) == "user"]
    rows = _until(lambda: (lambda r: r if ("delivered", None, True) in r else None)(_send_rows(shell, "pg-late")), 6)
    assert rows == [("unknown", "timeout", None), ("delivered", None, True)], rows


def test_a_late_refusal_puts_the_line_into_the_outbox_and_the_next_poll_types_it(shell, monkeypatch):
    """Rule 1b: the driver answers late AND refuses (his draft in the box): nothing was typed, so the line goes into the outbox then —
    the hook would deliver it if a turn began — and the next poll after NUDGE_GAP types it once the box is clear."""
    base, app = shell["base"], shell["app"]
    monkeypatch.setattr(fleet.FleetClient, "NUDGE_TIMEOUT", 0.3)
    _slow_stub(shell, sleep=0.8, rc=3, why=NOT_TYPED_BOX)
    _idle(shell)
    r = _post(base + "/api/session/waity/send", {"text": "refused late", "send": "pg-lref"})
    assert r["why"] == "timeout" and r["label"] == "typing the line into its console" and _outbox(shell) == [], r
    v = _until(lambda: (lambda v: v if v["sends"][0]["state"] == "queued" else None)(_view(base, "waity")), 6)
    assert v and v["sends"][0]["label"].startswith("queued — idle, could not type it: pid 14's input box is not empty"), v and v["sends"]
    assert _outbox(shell) and _outbox(shell)[0].endswith(".pg-lref.json") and _typed(shell) == [], _outbox(shell)
    (shell["tmp"] / "nudge.rc").unlink()
    (shell["tmp"] / "nudge.sleep").unlink()
    app.NUDGE_GAP = 0
    v = _view(base, "waity")
    assert _typed(shell) == ["refused late"] and v["sends"][0]["state"] == "delivered" and _outbox(shell) == [], (v["sends"], _outbox(shell))
    rows = _send_rows(shell, "pg-lref")
    assert rows[:2] == [("unknown", "timeout", None), ("type-refused", "pid 14's input box is not empty — the line waits in AFOS until the box is clear", True)], rows
    assert rows[-1] == ("delivered", None, None), rows


def test_a_second_line_while_a_typing_is_in_flight_or_unknown_starts_no_second_driver_and_is_typed_after(shell, monkeypatch):
    """Rule 2: two lines sent quickly (CFG-1457: "it is a common use case to type two lines in short succession"): the second
    waits in the outbox while the first is typed or its verdict is unknown; once the first has settled the poll types the second —
    in order, each a prompt of its own, never two drivers at once into one pane."""
    base, app = shell["base"], shell["app"]
    monkeypatch.setattr(fleet.FleetClient, "NUDGE_TIMEOUT", 0.3)
    _slow_stub(shell, sleep=1.5)
    _idle(shell)
    r1 = _post(base + "/api/session/waity/send", {"text": "first", "send": "pg-w1"})
    r2 = _post(base + "/api/session/waity/send", {"text": "second", "send": "pg-w2"})
    assert len(_nudges(shell)) == 1, "one driver run for two lines"
    assert r1["why"] == "timeout" and r2["why"] == "queued" and r2["label"] == "queued — idle, waits for the line being typed", (r1, r2)
    assert [x.split(".")[1] for x in _outbox(shell)] == ["pg-w2"], "only the second waits as a file"
    app.NUDGE_GAP = 0
    for _ in range(3):
        _view(base, "waity")
    assert len(_nudges(shell)) == 1, "the first's verdict unknown: no second driver"
    v = _until(lambda: (lambda v: v if {s["id"]: s["state"] for s in v["sends"]} == {"pg-w1": "delivered", "pg-w2": "delivered"} else None)(_view(base, "waity")), 8)
    assert v, _view(base, "waity")["sends"]
    assert _typed(shell) == ["first", "second"] and len(_nudges(shell)) == 2 and _outbox(shell) == [], (_typed(shell), _nudges(shell), _outbox(shell))


def test_a_refused_typing_is_refused_at_once_and_tried_again_after_nudge_gap(shell, monkeypatch):
    """Rule 3: a driver that answers a refusal in time (the box not empty) is no unknown — the label says why, the line waits as a
    file, the next poll after NUDGE_GAP tries again."""
    base, app = shell["base"], shell["app"]
    monkeypatch.setattr(fleet.FleetClient, "NUDGE_TIMEOUT", 2)
    _slow_stub(shell, sleep=0, rc=3, why=NOT_TYPED_BOX)
    _idle(shell)
    r = _post(base + "/api/session/waity/send", {"text": "later", "send": "pg-ref"})
    assert r["label"].startswith("queued — idle, could not type it: pid 14's input box is not empty"), r
    app.NUDGE_GAP = 0
    _view(base, "waity")
    assert len(_nudges(shell)) == 2, "a refusal in time keeps the old rhythm"


def test_the_fleet_client_hands_the_late_nudge_verdict_back_and_passes_the_line(tmp_path):
    """fleet.FleetClient.nudge(ordered, late=…, line=…): a driver past NUDGE_TIMEOUT answers `timeout` at once and is never killed; its
    verdict reaches `late` when it ends (CFG-1379's shape for sends, CFG-1765 for the wake); with `line` the script gets
    `--line <text>` after the order (CFG-1768), without it the wake word stays the driver's business."""
    script = tmp_path / "fs.sh"
    script.write_text("#!/usr/bin/env bash\n[ \"$1\" = nudge ] || exit 2\nprintf '%s\\n' \"$(printf '%s\\x1f' \"$@\")\" >> \"$STUB_ARGV\"\nsleep 0.8\necho typed\n")
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    os.environ["STUB_ARGV"] = str(tmp_path / "argv.log")
    c = fleet.FleetClient(str(script), "waity")
    c.NUDGE_TIMEOUT = 0.2
    got = []
    t0 = time.monotonic()
    v = c.nudge("his words", late=got.append, line="his words")
    assert v["why"] == "timeout" and v["ok"] is False and time.monotonic() - t0 < 0.7, v
    assert _until(lambda: got, 4) and got[0] == {"ok": True, "why": None, "rc": 0, "detail": ""}, got
    c.NUDGE_TIMEOUT = 3
    assert c.nudge("again") == {"ok": True, "why": None, "rc": 0, "detail": ""}, "without `late` it answers as before"
    argv = [l.rstrip("\x1f").split("\x1f") for l in (tmp_path / "argv.log").read_text().splitlines()]
    assert argv[0] == ["nudge", "waity", "--ordered", "his words", "--line", "his words"], argv
    assert argv[1] == ["nudge", "waity", "--ordered", "again"], argv


def test_a_line_queued_busy_is_typed_within_seconds_of_the_turns_end_without_a_page_poll(shell):
    """Measured 2026-12-25 (the coordinator): a line for the busy cfg session, queued 14:24:43, was delivered 14:41:56 — its turn had
    ended ~14:36 with only background agents left (record "shell"), and nothing looked at the outbox until the hook's next tool
    step: mail_poll ran on page polls alone. The server's own mail tick types it, page or no page: one tick once the record says
    shell, and the ticker thread does it by itself within a few MAIL_TICKs."""
    base, app = shell["base"], shell["app"]
    from test_mailbox_server import _nudge_stub
    _nudge_stub(shell)   # the record says busy (the list) — a turn in flight
    r = _post(base + "/api/session/waity/send", {"text": "while it works", "send": "pg-turn"})
    assert r["why"] == "queued" and r["label"] == "queued — busy" and _nudges(shell) == [], r
    app.mail_tick()
    assert _nudges(shell) == [], "still busy: a tick types nothing"
    assert app.mailbox.pending_projects() == ["waity"]
    _idle(shell, status="shell")   # the turn ended; background agents run on — no page polls
    app.mail_tick()
    assert _typed(shell) == ["while it works"], "the tick typed it the moment the record said shell"
    v = _view(base, "waity")
    assert [(s["id"], s["state"]) for s in v["sends"]] == [("pg-turn", "delivered")], v["sends"]
    assert app.mailbox.pending_projects() == [] and _outbox(shell) == []
    # the thread: a second line while busy again (the record says busy: a new turn), then the turn ends — typed by the ticker alone
    _idle(shell, status="busy")
    r = _post(base + "/api/session/waity/send", {"text": "and again", "send": "pg-turn2"})
    assert r["label"] == "queued — busy" and len(_nudges(shell)) == 1, r
    app.MAIL_TICK = 0.2
    app.start_mail_tick()
    try:
        time.sleep(0.5)
        assert len(_nudges(shell)) == 1, "busy: the ticker types nothing"
        _idle(shell, status="shell")
        assert _until(lambda: _typed(shell) == ["while it works", "and again"], 5), "the ticker typed it within seconds of the turn's end, no page involved"
        assert _until(lambda: not app.mailbox.pending_projects(), 5), "and the ledger knows"
    finally:
        app._mail_stop.set()
    rows = [(x["result"], x["why"]) for x in _rows(shell) if x.get("send") == "pg-turn2"]
    assert rows == [("queued", "busy"), ("delivered", None)], rows


def test_the_mail_ticker_runs_on_the_live_shell_only_and_reads_nothing_without_lines(shell, monkeypatch):
    """No thread in a test shell (cfg.platform unset); a tick with nothing queued runs no list and touches no session."""
    app = shell["app"]
    assert not app._mail_stop.is_set() and app.MAIL_TICK == 3
    from test_send_timeout import _calls_of
    before = len(_calls_of(shell))
    app.mail_tick()
    assert app.mailbox.pending_projects() == [] and len(_calls_of(shell)) == before, "nothing waiting: the driver is not even listed"


def test_a_bare_wake_word_at_an_empty_outbox_is_blocked_by_the_sessions_hook(shell):
    """Rule 4: the session's own UserPromptSubmit hook blocks a stray wake word — Claude Code erases the prompt, the one-line reason
    goes to the console, the model never sees a turn (the "Nothing new from you in AFOS this time" reply is gone). AFOS types no
    word any more (CFG-1768), but an older AFOS, a caretaker or a hand-typed `afos` still meet this rule."""
    (shell["tmp"] / ".afd-msgs" / ".lines" / "waity").mkdir(parents=True, exist_ok=True)
    os.chmod(shell["tmp"] / ".afd-msgs" / ".lines", 0o700)
    os.chmod(shell["tmp"] / ".afd-msgs" / ".lines" / "waity", 0o700)
    h = _hook(shell, event="UserPromptSubmit")
    assert h.blocked is True and h.ctx == "", (h.stdout, h.stderr)
    d = json.loads(h.stdout)
    assert d["decision"] == "block" and "afos" in d["reason"] and "\n" not in d["reason"].strip(), d
    assert "hookSpecificOutput" not in d, "nothing for the model"
