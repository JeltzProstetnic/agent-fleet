"""What is left of the chat send's TYPING path after CFG-1705 (the owner, Q-1705-REDESIGN): nothing types a line any more.

CFG-1379 (live 2026-12-08 23:30:52 → 23:31:21, the DEV: "ok what i tried to send didnt get sent"): a 1.9 KB paste's driver ran
past the fleet client's 30 s; the line was in the Coordinator as a queued prompt, AFOS logged `refused, why: other`, the page
offered "send again" and the paste went in a second time. CFG-1457 then queued lines behind a driver and held them behind a
refusal; CFG-1471 held lines for a waiting question. Since CFG-1705 S3/S4 every line for a session on this machine is MAIL —
a file in its outbox, delivered by its own hook (a busy session at its next tool step, one at a question at the step after the
answer, an idle one at the prompt a one-word wake gives it) — and the typing queue (aos/sends.py) is gone with its tests;
tests/test_mailbox_server.py has the mail cases, hook and all. What stays here: CFG-1471's exception (a line that is exactly an
option of the ONE question the session's hook holds answers it through the slot) and the stubs other suites share. No real
session is touched."""
import json
import os
import stat
import time

from test_dialog_round import ROUND, _get, _post, hold_slot, shell, take_slot, write_round  # noqa: F401 — the fixture: fake driver, fake sessions

LEN_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  send) echo "$3" >> "$STUB/done"; echo "sent to $2" ;;
  *) exit 2 ;;
esac
"""


def _calm(sh):
    """waity's open question answered: the shell's waity waits at a round."""
    write_round(sh["trs"][14], answered=True)
    sh["app"]._cache.pop("sessions", None)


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


def _len_stub(sh, timeout=None):
    script = sh["tmp"] / "fs.sh"
    script.write_text(LEN_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    if timeout is not None:
        sh["app"].fleet_client.timeout = timeout
    _calm(sh)


def _done(sh):
    p = sh["tmp"] / "done"
    return p.read_text().splitlines() if p.exists() else []


def _calls_of(sh):
    p = sh["tmp"] / "calls.log"
    return [l.rstrip("\x1f").split("\x1f") for l in p.read_text().splitlines()] if p.exists() else []


def test_an_unknown_session_404s_and_the_driver_never_types_a_line(shell):
    base = shell["base"]
    _len_stub(shell)
    import urllib.error
    try:
        _get(base + "/api/session/nobody")
        raise AssertionError("an unknown project answered")
    except urllib.error.HTTPError as e:
        assert e.code == 404
    r = _post(base + "/api/session/waity/send", {"text": "never typed", "send": "pg-nt"})
    assert r["why"] == "queued" and _done(shell) == [] and not any(c[0] == "send" for c in _calls_of(shell)), r
    assert not os.path.exists(os.path.join(os.path.dirname(__file__), "..", "aos", "sends.py")), "the typing queue is gone (CFG-1705 S4)"


# ---- CFG-1471's exception, kept: a line that is exactly an option's number or label of the ONE question the session waits at
# answers it (as the card's pick would) — only a question the session's hook HOLDS (the answer goes into its slot as data); an
# unheld question is Claude Code's own picker and the line is mail for after the answer, never typed into it (CFG-1503, CFG-1705) ----
ONE = {"id": "toolu_one", "questions": ROUND["questions"][:1]}   # "One card (Recommended)", "One card per question", "Console only"


def _asked(sh):
    return [c for c in _calls_of(sh) if len(c) > 1 and c[1] == "answer"]


def test_a_line_that_is_exactly_an_option_number_or_label_answers_the_one_held_question_instead(shell):
    base = shell["base"]
    write_round(shell["trs"][14], ask=ONE)
    shell["app"]._cache.pop("sessions", None)
    r = _post(base + "/api/session/waity/send", {"text": " 2 "})
    assert r["ok"] is False and r["why"] == "queued" and r["hold"] == "question" and not r.get("answered"), f"an unheld question's option is mail for after the answer, not typed: {r}"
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
    for text in ("5", "two words", "One card", "0"):   # not an option: mail like any line, waiting for the answer
        r = _post(base + "/api/session/waity/send", {"text": text})
        assert r["ok"] is False and r["why"] == "queued" and r["hold"] == "question" and r["label"].startswith("waiting — at a question"), (text, r)
    assert not (shell["tmp"] / ".afd-msgs" / ".ask" / "waity.answer").exists(), "nothing written into the slot for a line that is no option"
    assert not any(c[0] in ("send", "14") for c in _calls_of(shell)), "nothing typed, nothing else answered"
    # the Coordinator's tab the same way (its question in its transcript, held by its hook)
    shell["trs"][11] = shell["tmp"] / "coord.jsonl"
    write_round(shell["trs"][11], ask=ONE)
    shell["app"]._cache.pop("sessions", None)
    r = _post(base + "/api/chat", {"text": "say more about this"})
    assert r["ok"] is False and r["why"] == "queued" and r["hold"] == "question" and "pending" not in r, r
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
    assert r["why"] == "queued" and r["hold"] == "question" and _asked(shell) == [], r
    from aos.dialog import option_pick
    q = ONE["questions"][0]
    assert [option_pick(q, t) for t in ("1", " 3 ", "console only", "ONE CARD (recommended)", "One card", "4", "0", "", "1 2")] == [1, 3, 3, 1, None, None, None, None, None]
    assert option_pick({"options": [{"label": "Yes"}, {"label": "yes"}]}, "yes") is None, "two options with that label: none picked"
