"""CFG-1379 (live 2026-12-08 23:30:52 → 23:31:21, the DEV: "ok what i tried to send didnt get sent"): a 1.9 KB paste's driver ran
past the fleet client's 30 s; the line was in the Coordinator as a queued prompt, AFOS logged `refused, why: other`, the page
offered "send again" and the paste went in a second time. A send whose driver is still at work is `unknown` — the request
answers `why: "timeout"` with the send's id, the view carries the driver's verdict under `sends` once it has one, and the log
holds both the unknown and the late outcome. While a driver is still typing into a session, a second line to it is refused
with `why: "typing"` — two drivers on one input box clear each other's text. The session layer is a slow fake typer: the
fleet-session stub sleeps longer than the client's timeout, then exits as told. No real session is touched."""
import json
import os
import stat
import time

from test_dialog_round import ROUND, _get, _post, hold_slot, shell, take_slot, write_round  # noqa: F401 — the fixture: fake driver, fake sessions

SLOW_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  send) sleep "$(cat "$STUB/sleep" 2>/dev/null || echo 0)"
        echo "$3" >> "$STUB/done"
        if [ -f "$STUB/send.rc" ]; then echo "remote-session: $(cat "$STUB/send.why")" >&2; exit "$(cat "$STUB/send.rc")"; fi
        echo "sent to $2" ;;
  *) exit 2 ;;
esac
"""


def _calm(sh):
    """waity's open question answered: the shell's waity waits at a round, and since CFG-1471 a line sent to a waiting session is
    held for its answer — these tests are about the queue's typing, so the session must not wait."""
    write_round(sh["trs"][14], answered=True)
    sh["app"]._cache.pop("sessions", None)


def _slow(sh, seconds):
    script = sh["tmp"] / "fs.sh"
    script.write_text(SLOW_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    (sh["tmp"] / "sleep").write_text(str(seconds))
    sh["app"].fleet_client.timeout = 0.6   # at() copies it: every per-project client waits this long
    _calm(sh)


def _rows(sh):
    p = os.path.join(sh["app"].cfg.state_dir, "chat-sends.jsonl")
    return [json.loads(l) for l in open(p, encoding="utf-8")] if os.path.exists(p) else []


def _until(pred, seconds=8):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        v = pred()
        if v:
            return v
        time.sleep(0.1)
    return pred()


def _sends(base, key):
    return _get(f"{base}/api/session/{key}").get("sends")


# ---- CFG-1457 part 1 (the user 2026-12-11: "oh and wait until thit shows in the console then send this one - thats not the level
# of automation i would have expected in 2026"; "i should not need to press sdend again for something easily automatable and
# predictable"; "it is a common use case to type two lines in short succession, cant be so hard, thats what i ordered the queue
# for"): a line sent while an earlier one is still being typed into the session waits in AFOS's own queue and goes in by
# itself, strictly in order, each after the one before it was delivered; only a real refusal asks him to send again ----
LEN_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  send) echo "start $(date +%s.%N) ${3:0:12}" >> "$STUB/timeline"
        if [ "${#3}" -gt 1000 ]; then sleep 3; else sleep 0.3; fi   # ~3 s per 1,000 characters typed, as the real driver
        echo "end $(date +%s.%N) ${3:0:12}" >> "$STUB/timeline"
        echo "$3" >> "$STUB/done"
        if [ -f "$STUB/send.rc" ] && [ "${#3}" -gt 1000 ]; then echo "remote-session: $(cat "$STUB/send.why")" >&2; exit "$(cat "$STUB/send.rc")"; fi
        echo "sent to $2" ;;
  *) exit 2 ;;
esac
"""


def _len_stub(sh, timeout=None):
    script = sh["tmp"] / "fs.sh"
    script.write_text(LEN_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    if timeout is not None:
        sh["app"].fleet_client.timeout = timeout
    _calm(sh)


def _post_bg(url, body, out, key):
    import threading
    t = threading.Thread(target=lambda: out.__setitem__(key, (_post(url, body), time.monotonic())), daemon=True)
    t.start()
    return t


def _timeline(sh):
    rows = [l.split(" ", 2) for l in (sh["tmp"] / "timeline").read_text().splitlines()]
    return [(kind, float(ts), what) for kind, ts, what in rows]


def test_a_second_line_sent_while_the_first_is_typed_waits_and_goes_in_by_itself_in_order(shell):
    """The user's case, reproduced: a 2,000-character line, then 1 s later a short one, into the same session. Before: the second was
    refused ("a line is still being typed … then send this one") and needed "send again"."""
    base = shell["base"]
    _len_stub(shell)   # the client's real 30-s wait: the long line's request answers once it is typed
    long_line = ("a long line to the session, typed in pieces. " * 50)[:1999] + "."   # 2,000 characters: the most a line may have
    assert len(long_line) == 2000
    got = {}
    t0 = time.monotonic()
    a = _post_bg(base + "/api/session/waity/send", {"text": long_line}, got, "a")
    time.sleep(1.0)
    rb = _post(base + "/api/session/waity/send", {"text": "and the second line"})
    tb = time.monotonic() - t0
    print(f"second line answered after {tb:.2f} s: {rb}")
    assert rb["ok"] is False and rb["why"] == "queued" and isinstance(rb["send"], int), f"refused instead of queued: {rb}"
    assert rb["sent"] == "and the second line" and tb < 2.0, rb
    assert "error" not in rb, f"a queued line is no refusal — nothing for him to do: {rb}"
    a.join(15)
    ra, ta = got["a"]
    print(f"first line answered after {ta - t0:.2f} s: {json.dumps(ra)[:100]}")
    assert ra["ok"] is True, ra
    s = _until(lambda: (x := _sends(base, "waity")) and x[-1]["state"] == "delivered" and x, 10)
    print("sends:", s)
    assert s == [{"id": rb["send"], "state": "delivered", "why": None, "detail": None}], s
    done = (shell["tmp"] / "done").read_text().splitlines()
    assert done == [" ".join(long_line.split()), "and the second line"], f"not in order: {done}"
    tl = _timeline(shell)
    print("timeline:", tl)
    starts = [x for x in tl if x[0] == "start"]
    ends = [x for x in tl if x[0] == "end"]
    assert len(starts) == 2 and starts[1][1] >= ends[0][1], f"the second driver started before the first ended: {tl}"
    rows = [(x["project"], x["result"], x["why"], x.get("late")) for x in _rows(shell)]
    assert rows == [("waity", "queued", None, None), ("waity", "delivered", None, None), ("waity", "delivered", None, True)], rows


def test_lines_queued_behind_a_driver_that_outlives_the_wait_go_in_one_after_the_other(shell):
    base = shell["base"]
    _len_stub(shell, timeout=0.6)   # the first answers `timeout` (unknown); its late verdict sends the next
    long_line = "x" * 1500
    r1 = _post(base + "/api/session/waity/send", {"text": long_line})
    assert r1["why"] == "timeout", r1
    r2 = _post(base + "/api/session/waity/send", {"text": "second"})
    r3 = _post(base + "/api/session/waity/send", {"text": "third"})
    assert (r2["why"], r3["why"]) == ("queued", "queued") and r2["send"] < r3["send"], (r2, r3)
    queued = _sends(base, "waity")
    assert [x["state"] for x in queued] == ["typing", "queued", "queued"], queued
    s = _until(lambda: (x := _sends(base, "waity")) and all(e["state"] == "delivered" for e in x) and x, 15)
    print("sends:", s)
    assert [e["state"] for e in s] == ["delivered"] * 3, s
    assert (shell["tmp"] / "done").read_text().splitlines() == [long_line, "second", "third"]
    tl = _timeline(shell)
    for i in (1, 2):   # each driver after the one before it ended
        assert [x for x in tl if x[0] == "start"][i][1] >= [x for x in tl if x[0] == "end"][i - 1][1], tl


# ---- CFG-1457 hold (decided on the user's "i should not need to press send again for something easily automatable and
# predictable"): a real refusal of a line (the session waits at a question, or is not running) no longer refuses the lines queued
# behind it — they are HELD, never typed while it is refused, and AFOS sends them itself, in order, once the refused line goes in
# (his "send again", which carries `again`: the refused line's send id) or once he drops it (POST …/release). A line he sends
# meanwhile goes behind them, held too ----
def _refuse_long(sh):
    (sh["tmp"] / "send.rc").write_text("3")   # a long line meets a dialog: a real refusal (LEN_STUB refuses only lines > 1,000)
    (sh["tmp"] / "send.why").write_text("refused: pid 14 shows a dialog — nothing typed")


def _done(sh):
    p = sh["tmp"] / "done"
    return p.read_text().splitlines() if p.exists() else []


def test_lines_behind_a_real_refusal_are_held_and_go_in_by_themselves_once_it_is_sent_again(shell):
    base = shell["base"]
    _len_stub(shell, timeout=0.6)
    _refuse_long(shell)
    r1 = _post(base + "/api/session/waity/send", {"text": "y" * 1500})
    r2 = _post(base + "/api/session/waity/send", {"text": "behind it"})
    assert (r1["why"], r2["why"]) == ("timeout", "queued"), (r1, r2)
    s = _until(lambda: (x := _sends(base, "waity")) and x[0]["state"] == "refused" and x[1]["state"] != "queued" and x, 15)
    print("after the refusal:", s)
    assert (s[0]["id"], s[0]["state"], s[0]["why"]) == (r1["send"], "refused", "dialog") and s[0]["detail"].startswith("refused: pid 14"), s
    assert s[1] == {"id": r2["send"], "state": "held", "why": None, "detail": None}, f"held, not refused: {s}"
    # a line he sends now goes behind the held one — held too, never typed past them
    r3 = _post(base + "/api/session/waity/send", {"text": "a third"})
    print("a third:", r3)
    assert r3["ok"] is False and r3["why"] == "held" and r3["send"] > r2["send"] and r3["sent"] == "a third" and "error" not in r3, r3
    time.sleep(1.0)
    assert _done(shell) == ["y" * 1500], f"a held line was typed while the line before it is refused: {_done(shell)}"
    assert [x["state"] for x in _sends(base, "waity")] == ["refused", "held", "held"], _sends(base, "waity")
    # he answered the question and sends the refused line again: it goes in first, the held ones follow by themselves, in order
    (shell["tmp"] / "send.rc").unlink()
    r1b = _post(base + "/api/session/waity/send", {"text": "y" * 1500, "again": r1["send"]})
    print("sent again:", r1b)
    assert r1b["why"] in ("timeout", None) and r1b.get("why") != "held", f"the line sent again waits behind the held ones: {r1b}"
    got = _until(lambda: len(_done(shell)) == 4 and _done(shell), 20)
    print("done:", [d[:12] for d in got or _done(shell)])
    assert _done(shell) == ["y" * 1500, "y" * 1500, "behind it", "a third"], [d[:12] for d in _done(shell)]
    s = _until(lambda: (x := _sends(base, "waity")) and all(e["state"] in ("delivered", "refused") for e in x) and x, 10)
    assert [(e["id"], e["state"]) for e in s if e["id"] in (r2["send"], r3["send"])] == [(r2["send"], "delivered"), (r3["send"], "delivered")], s
    tl = _timeline(shell)
    starts, ends = [x for x in tl if x[0] == "start"], [x for x in tl if x[0] == "end"]
    for i in range(1, len(starts)):   # each driver after the one before it ended
        assert starts[i][1] >= ends[i - 1][1], tl
    # nothing held any more: the next line goes in at once
    assert _post(base + "/api/session/waity/send", {"text": "fresh"})["ok"] is True


def test_a_refusal_inside_the_request_names_its_send_and_holds_the_line_queued_meanwhile(shell):
    """The refused line's own request answers (the client's 30-s wait outlives the driver): it names the send, so "send again"
    can say which line it is; the line queued while it was typed is held."""
    base = shell["base"]
    _len_stub(shell)   # the client's real wait: the long line's request answers once it is refused
    _refuse_long(shell)
    got = {}
    a = _post_bg(base + "/api/session/waity/send", {"text": "z" * 1500}, got, "a")
    time.sleep(1.0)
    r2 = _post(base + "/api/session/waity/send", {"text": "queued meanwhile"})
    assert r2["why"] == "queued", r2
    a.join(15)
    r1 = got["a"][0]
    print("refused in the request:", r1)
    assert r1["ok"] is False and r1["why"] == "dialog" and isinstance(r1.get("send"), int), r1
    s = _until(lambda: (x := _sends(base, "waity")) and x[-1]["state"] == "held" and x, 5)
    assert s == [{"id": r2["send"], "state": "held", "why": None, "detail": None}], s
    (shell["tmp"] / "send.rc").unlink()
    other = _post(base + "/api/session/waity/send", {"text": "not the refused one", "again": 99999})
    assert other["why"] == "held", f"another send's id goes nowhere first: {other}"
    r1b = _post(base + "/api/session/waity/send", {"text": "z" * 1500, "again": r1["send"]})
    assert r1b["ok"] is True, r1b
    _until(lambda: len(_done(shell)) == 4, 10)
    d = _done(shell)
    print("done:", [x[:16] for x in d])
    assert d == ["z" * 1500, "z" * 1500, "queued meanwhile", "not the refused one"], [x[:16] for x in d]


def test_dropping_the_refused_line_lets_the_held_lines_go_in(shell):
    base = shell["base"]
    _len_stub(shell, timeout=0.6)
    _refuse_long(shell)
    r1 = _post(base + "/api/session/waity/send", {"text": "y" * 1500})
    r2 = _post(base + "/api/session/waity/send", {"text": "behind it"})
    _until(lambda: (x := _sends(base, "waity")) and x[-1]["state"] == "held", 15)
    (shell["tmp"] / "send.rc").unlink()
    no = _post(base + "/api/session/waity/release", {"send": r2["send"]})
    assert no["ok"] is False and "error" in no and _sends(base, "waity")[-1]["state"] == "held", f"only the refused line's id releases: {no}"
    rr = _post(base + "/api/session/waity/release", {"send": r1["send"]})
    print("released:", rr)
    assert rr == {"ok": True, "released": [r2["send"]]}, rr
    _until(lambda: "behind it" in _done(shell), 10)
    assert _done(shell) == ["y" * 1500, "behind it"], _done(shell)
    rows = [(x["result"], x["why"]) for x in _rows(shell)]
    assert ("held", None) in rows and ("delivered", None) in rows, rows


def test_the_coordinator_tab_holds_and_sends_again_the_same_way(shell):
    base = shell["base"]
    _len_stub(shell, timeout=0.6)
    _refuse_long(shell)
    r1 = _post(base + "/api/chat", {"text": "w" * 1500})
    r2 = _post(base + "/api/chat", {"text": "after it"})
    assert (r1["why"], r2["why"]) == ("timeout", "queued"), (r1, r2)
    _until(lambda: (x := _sends(base, "cfg-agent-fleet")) and x[-1]["state"] == "held", 15)
    r3 = _post(base + "/api/chat", {"text": "and later"})
    assert r3["ok"] is False and r3["why"] == "held" and "pending" not in r3 and not r3.get("reply"), r3
    (shell["tmp"] / "send.rc").unlink()
    _post(base + "/api/chat", {"text": "w" * 1500, "again": r1["send"]})
    _until(lambda: len(_done(shell)) == 4, 20)
    assert _done(shell) == ["w" * 1500, "w" * 1500, "after it", "and later"], [d[:10] for d in _done(shell)]


def test_the_coordinator_tab_queues_the_same_way(shell):
    base = shell["base"]
    _len_stub(shell, timeout=0.6)
    r1 = _post(base + "/api/chat", {"text": "z" * 1500})
    r2 = _post(base + "/api/chat", {"text": "and another"})
    assert r1["why"] == "timeout" and r2["ok"] is False and r2["why"] == "queued" and isinstance(r2["send"], int), (r1, r2)
    assert "pending" not in r2 and not r2.get("reply"), f"no refusal text in the chat: {r2}"
    s = _until(lambda: (x := _sends(base, "cfg-agent-fleet")) and all(e["state"] == "delivered" for e in x) and x, 15)
    assert [e["state"] for e in s] == ["delivered", "delivered"], s
    assert (shell["tmp"] / "done").read_text().splitlines() == ["z" * 1500, "and another"]


def test_a_send_whose_driver_outlives_the_wait_is_unknown_then_settled_by_the_drivers_verdict(shell):
    app, base = shell["app"], shell["base"]
    _slow(shell, 2)
    line = "└ FAILED prototypes/aos-shell/tests/test_transcript.py::test_x - AssertionError: a long paste " * 3
    t0 = time.monotonic()
    r = _post(base + "/api/session/waity/send", {"text": line})
    dt = time.monotonic() - t0
    print(f"POST answered after {dt:.2f} s: {json.dumps(r)[:120]}")
    assert dt < 1.6, "answered at the client's timeout, not when the driver ends"
    assert r["ok"] is False and r["why"] == "timeout" and isinstance(r["send"], int), r
    assert r["sent"] == " ".join(line.split()), "the line as the session gets it, for the transcript match"
    sends = _sends(base, "waity")
    assert sends == [{"id": r["send"], "state": "typing", "why": None, "detail": None}], sends
    # a second line into the same session while the first driver is still at work: never typed over it — it waits in AFOS's
    # queue and goes in by itself once the first is in (CFG-1457: no "send again" for this)
    r2 = _post(base + "/api/session/waity/send", {"text": "did you get it?"})
    assert r2["ok"] is False and r2["why"] == "queued" and isinstance(r2["send"], int) and "error" not in r2, r2
    assert [x["state"] for x in _sends(base, "waity")] == ["typing", "queued"], "the queued line is listed for the page"
    # another session is not held up by waity's driver
    (shell["tmp"] / "sleep").write_text("0")
    assert _post(base + "/api/session/cfg-agent-fleet/send", {"text": "to the coordinator"})["ok"] is True
    # the driver finishes with 0: the verdict is delivered, then the queued line goes in; both stay listed for the page
    got = _until(lambda: (s := _sends(base, "waity")) and all(e["state"] == "delivered" for e in s) and s)
    assert got == [{"id": r["send"], "state": "delivered", "why": None, "detail": None},
                   {"id": r2["send"], "state": "delivered", "why": None, "detail": None}], got
    done = (shell["tmp"] / "done").read_text().splitlines()   # the quick one ends first; the slow one was left to finish, not killed
    assert sorted(done) == sorted([" ".join(line.split()), "to the coordinator", "did you get it?"]), done
    assert done.index("did you get it?") > done.index(" ".join(line.split())), f"the queued line went in before the first: {done}"
    # once the queue is empty, the session takes lines at once again
    assert _post(base + "/api/session/waity/send", {"text": "one more"})["ok"] is True
    rows = [(x["project"], x["result"], x["why"], x["text"], x.get("late")) for x in _rows(shell)]
    assert rows == [
        ("waity", "unknown", "timeout", r["sent"][:40], None),
        ("waity", "queued", None, "did you get it?", None),
        ("cfg-agent-fleet", "delivered", None, "to the coordinator", None),
        ("waity", "delivered", None, r["sent"][:40], True),
        ("waity", "delivered", None, "did you get it?", True),
        ("waity", "delivered", None, "one more", None),
    ], rows


def test_a_late_refusal_carries_the_drivers_reason_and_the_coordinator_tab_follows_the_same_path(shell):
    app, base = shell["app"], shell["base"]
    _slow(shell, 1.5)
    (shell["tmp"] / "send.rc").write_text("3")
    (shell["tmp"] / "send.why").write_text("refused: pid 14 shows a dialog (an unanswered AskUserQuestion in its transcript), whose selector acts on single keys — nothing typed")
    r = _post(base + "/api/session/waity/send", {"text": "a slow one"})
    assert r["why"] == "timeout"
    got = _until(lambda: (s := _sends(base, "waity")) and s[0]["state"] != "typing" and s)
    assert got[0]["state"] == "refused" and got[0]["why"] == "dialog", got
    assert got[0]["detail"].startswith("refused: pid 14 shows a dialog"), got
    # the Coordinator tab (/api/chat): the same shape, the Coordinator's project in the view
    (shell["tmp"] / "send.rc").unlink()
    r = _post(base + "/api/chat", {"text": "a slow one to the coordinator"})
    assert r["ok"] is False and r["why"] == "timeout" and isinstance(r["send"], int) and "pending" not in r, r
    assert r["sent"] == "a slow one to the coordinator"
    assert _sends(base, "cfg-agent-fleet")[-1]["state"] == "typing"
    r2 = _post(base + "/api/chat", {"text": "and another"})
    assert r2["ok"] is False and r2["why"] == "queued" and "pending" not in r2, r2   # CFG-1457: queued, not refused
    got = _until(lambda: (s := _sends(base, "cfg-agent-fleet")) and all(e["state"] == "delivered" for e in s) and s)
    assert [e["state"] for e in got] == ["delivered", "delivered"], got
    rows = [(x["project"], x["result"], x["why"], x.get("late")) for x in _rows(shell)]
    assert rows == [("waity", "unknown", "timeout", None), ("waity", "refused", "dialog", True),
                    ("cfg-agent-fleet", "unknown", "timeout", None), ("cfg-agent-fleet", "queued", None, None),
                    ("cfg-agent-fleet", "delivered", None, True), ("cfg-agent-fleet", "delivered", None, True)], rows


def test_a_prompt_send_lists_no_late_entry_and_an_unknown_session_still_404s(shell):
    base = shell["base"]
    _calm(shell)
    assert _post(base + "/api/session/waity/send", {"text": "quick"})["ok"] is True
    assert _sends(base, "waity") == [], "a send answered within the wait is never listed — the page has its answer"
    from aos import sends as S
    s = S.Sends(now=lambda: 1000.0)
    i = s.open("p", "line")
    assert s.busy("p") == i and s.busy("q") is None and s.of("p") == [], "open, not late: typing, but nothing for the page"
    s.late(i)
    assert s.of("p") == [{"id": i, "state": "typing", "why": None, "detail": None}]
    s.settle(i, {"ok": True, "why": None, "rc": 0, "detail": ""})
    assert s.of("p") == [{"id": i, "state": "delivered", "why": None, "detail": None}] and s.busy("p") is None
    s._now = lambda: 1000.0 + S.KEEP + 1   # a settled verdict is kept KEEP seconds for the page, then dropped
    assert s.of("p") == []
    j = s.open("p", "quick")
    s.settle(j, {"ok": False, "why": "dialog", "rc": 3, "detail": "x"})
    assert s.of("p") == [] and s.busy("p") is None, "settled before any timeout: the request carried the answer, nothing kept"
    assert s.settle(999, {"ok": False, "why": "other", "rc": 4, "detail": "x"}) is None, "an unknown id changes nothing"


# ---- CFG-1471 (the user 2026-12-12: "can message queue be stopped from sending text while a question is waiting so we dont kill
# question dialogs all the time, and only send the text right after"): a line sent while the session waits at a question or dialog —
# the hook's held slot, the record's `waiting`, an open AskUserQuestion in its transcript — is HELD for the question, never typed into
# the dialog, and goes in by itself, in order, once the question is answered; a line that is exactly an option's number or label of
# the one question answers it (as the card's pick would) ----
ONE = {"id": "toolu_one", "questions": ROUND["questions"][:1]}   # "One card (Recommended)", "One card per question", "Console only"


def _asked(sh):
    return [c for c in _calls_of(sh) if len(c) > 1 and c[1] == "answer"]


def _calls_of(sh):
    p = sh["tmp"] / "calls.log"
    return [l.rstrip("\x1f").split("\x1f") for l in p.read_text().splitlines()] if p.exists() else []


def test_lines_sent_to_a_session_waiting_at_a_question_are_held_and_go_in_once_it_is_answered(shell):
    base = shell["base"]
    _len_stub(shell, timeout=0.6)
    write_round(shell["trs"][14])   # waity waits at its four-question round again
    shell["app"]._cache.pop("sessions", None)
    r1 = _post(base + "/api/session/waity/send", {"text": "do this next"})
    print("held:", r1)
    assert r1["ok"] is False and r1["why"] == "held" and r1["hold"] == "question" and isinstance(r1["send"], int) and r1["sent"] == "do this next", r1
    assert "error" not in r1 and "waiting" not in r1, "held, never refused — no 'send again'"
    r2 = _post(base + "/api/session/waity/send", {"text": "and then this"})
    assert r2["why"] == "held" and r2["hold"] == "question" and r2["send"] > r1["send"], r2
    time.sleep(0.8)
    assert _done(shell) == [], f"a line was typed into the waiting session: {_done(shell)}"
    s = _sends(base, "waity")
    assert s == [{"id": r1["send"], "state": "held", "why": None, "detail": None, "hold": "question"},
                 {"id": r2["send"], "state": "held", "why": None, "detail": None, "hold": "question"}], s
    assert _get(base + "/api/session/waity")["dialog"]["kind"] == "ask-console", "the card is still there (read-only: no hook holds it, CFG-1503)"
    # he answers it (in its console, say): the next poll sees the session no longer waits — the held lines go in, in order
    write_round(shell["trs"][14], answered=True)
    shell["app"]._cache.pop("sessions", None)
    _get(base + "/api/fleet-state")
    got = _until(lambda: len(_done(shell)) == 2 and _done(shell), 15)
    assert got == ["do this next", "and then this"], _done(shell)
    s = _until(lambda: (x := _sends(base, "waity")) and all(e["state"] == "delivered" for e in x) and x, 10)
    assert [(e["id"], e["state"], e.get("hold")) for e in s] == [(r1["send"], "delivered", None), (r2["send"], "delivered", None)], s
    rows = [(x["result"], x["why"]) for x in _rows(shell)]
    assert rows[:2] == [("held", "question"), ("held", "question")] and ("released", None) in rows and ("delivered", None) in rows, rows
    assert _post(base + "/api/session/waity/send", {"text": "fresh"})["ok"] is True, "nothing held any more: the next line goes in at once"


def test_a_line_that_is_exactly_an_option_number_or_label_answers_the_one_held_question_instead(shell):
    """CFG-1471's exception, through the hook's slot since CFG-1503: the line answers only a question the session's hook HOLDS (its
    answer is written into the slot as data); an unheld question is Claude Code's own picker and the line is held like any other —
    never typed into it (before: the driver's `answer` verb)."""
    base = shell["base"]
    write_round(shell["trs"][14], ask=ONE)
    shell["app"]._cache.pop("sessions", None)
    r = _post(base + "/api/session/waity/send", {"text": " 2 "})
    assert r["ok"] is False and r["why"] == "held" and r["hold"] == "question" and not r.get("answered"), f"an unheld question's option is held, not typed: {r}"
    assert _asked(shell) == [], _asked(shell)
    hold_slot(shell["tmp"], "waity", ONE)
    t = take_slot(shell["tmp"], "waity")
    r = _post(base + "/api/session/waity/send", {"text": " 2 "})
    t.join()
    print("answered by number:", r, t.taken)
    assert r["ok"] is True and r["answered"] is True and r["sent"] == "2" and "send" not in r, r
    assert t.taken and t.taken["kind"] == "answers" and t.taken["answers"] == [{"picks": [2], "text": ""}], t.taken
    hold_slot(shell["tmp"], "waity", ONE)
    t = take_slot(shell["tmp"], "waity")
    r = _post(base + "/api/session/waity/send", {"text": "console only"})   # the label, any case
    t.join()
    assert r["ok"] is True and r["answered"] is True, r
    assert t.taken and t.taken["answers"] == [{"picks": [3], "text": ""}], t.taken
    hold_slot(shell["tmp"], "waity", ONE)
    for text in ("5", "two words", "One card", "0"):   # not an option: held like any line
        r = _post(base + "/api/session/waity/send", {"text": text})
        assert r["ok"] is False and r["why"] == "held" and r["hold"] == "question", (text, r)
    assert not (shell["tmp"] / ".afd-msgs" / ".ask" / "waity.answer").exists(), "nothing written into the slot for a line that is no option"
    assert not any(c[0] in ("send", "14") for c in _calls_of(shell)), "nothing typed, nothing else answered"
    # the Coordinator's tab the same way (its question in its transcript, held by its hook)
    shell["trs"][11] = shell["tmp"] / "coord.jsonl"
    write_round(shell["trs"][11], ask=ONE)
    shell["app"]._cache.pop("sessions", None)
    r = _post(base + "/api/chat", {"text": "say more about this"})
    assert r["ok"] is False and r["why"] == "held" and r["hold"] == "question" and "pending" not in r, r
    hold_slot(shell["tmp"], "coord", ONE)
    t = take_slot(shell["tmp"], "coord")
    r = _post(base + "/api/chat", {"text": "1"})
    t.join()
    assert r["ok"] is True and r["answered"] is True and r["pending"] is False, r
    assert t.taken and t.taken["answers"] == [{"picks": [1], "text": ""}], t.taken
    assert not any(c[0] == "11" for c in _calls_of(shell))


def test_a_four_question_round_takes_no_bare_number_the_card_does(shell):
    base = shell["base"]   # the shell's waity waits at ROUND: four questions
    r = _post(base + "/api/session/waity/send", {"text": "2"})
    assert r["why"] == "held" and r["hold"] == "question" and _asked(shell) == [], r
    from aos.dialog import option_pick
    q = ONE["questions"][0]
    assert [option_pick(q, t) for t in ("1", " 3 ", "console only", "ONE CARD (recommended)", "One card", "4", "0", "", "1 2")] == [1, 3, 3, 1, None, None, None, None, None]
    assert option_pick({"options": [{"label": "Yes"}, {"label": "yes"}]}, "yes") is None, "two options with that label: none picked"


def test_a_queued_line_whose_turn_comes_while_a_question_waits_is_held_for_it(shell):
    base = shell["base"]
    _len_stub(shell, timeout=0.6)   # a long line types ~3 s
    r1 = _post(base + "/api/session/waity/send", {"text": "y" * 1500})
    r2 = _post(base + "/api/session/waity/send", {"text": "behind the long one"})
    assert (r1["why"], r2["why"]) == ("timeout", "queued"), (r1, r2)
    write_round(shell["trs"][14])   # the question comes up while the first is typed
    shell["app"]._cache.pop("sessions", None)
    s = _until(lambda: (x := _sends(base, "waity")) and x[0]["state"] == "delivered" and x[1]["state"] != "queued" and x, 15)
    print("after the first went in:", s)
    assert s[1] == {"id": r2["send"], "state": "held", "why": None, "detail": None, "hold": "question"}, f"held for the question, not typed into it: {s}"
    time.sleep(0.8)
    assert _done(shell) == ["y" * 1500], _done(shell)
    write_round(shell["trs"][14], answered=True)
    shell["app"]._cache.pop("sessions", None)
    _get(base + "/api/session/waity")   # the tab's poll pumps it too
    got = _until(lambda: len(_done(shell)) == 2 and _done(shell), 15)
    assert got == ["y" * 1500, "behind the long one"], _done(shell)
