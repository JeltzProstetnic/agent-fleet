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

from test_dialog_round import _get, _post, shell  # noqa: F401 — the fixture: fake driver, fake sessions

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


def _slow(sh, seconds):
    script = sh["tmp"] / "fs.sh"
    script.write_text(SLOW_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    (sh["tmp"] / "sleep").write_text(str(seconds))
    sh["app"].fleet_client.timeout = 0.6   # at() copies it: every per-project client waits this long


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
    # a second line into the same session while the first driver is still at work: refused, named — never typed over it
    r2 = _post(base + "/api/session/waity/send", {"text": "did you get it?"})
    assert r2["ok"] is False and r2["why"] == "typing" and "still being typed" in r2["error"], r2
    assert len(_sends(base, "waity")) == 1, "the refused second line is no send of its own"
    # another session is not held up by waity's driver
    (shell["tmp"] / "sleep").write_text("0")
    assert _post(base + "/api/session/cfg-agent-fleet/send", {"text": "to the coordinator"})["ok"] is True
    # the driver finishes with 0: the verdict is delivered; the entry stays listed for the page to pick up
    got = _until(lambda: (s := _sends(base, "waity")) and s[0]["state"] != "typing" and s)
    assert got == [{"id": r["send"], "state": "delivered", "why": None, "detail": None}], got
    done = (shell["tmp"] / "done").read_text().splitlines()   # the quick one ends first; the slow one was left to finish, not killed
    assert sorted(done) == sorted([" ".join(line.split()), "to the coordinator"]), done
    # once settled, the session takes lines again
    assert _post(base + "/api/session/waity/send", {"text": "did you get it?"})["ok"] is True
    rows = [(x["project"], x["result"], x["why"], x["text"], x.get("late")) for x in _rows(shell)]
    assert rows == [
        ("waity", "unknown", "timeout", r["sent"][:40], None),
        ("waity", "refused", "typing", "did you get it?", None),
        ("cfg-agent-fleet", "delivered", None, "to the coordinator", None),
        ("waity", "delivered", None, r["sent"][:40], True),
        ("waity", "delivered", None, "did you get it?", None),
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
    assert r2["ok"] is False and r2["why"] == "typing" and "pending" not in r2, r2
    got = _until(lambda: (s := _sends(base, "cfg-agent-fleet")) and s[-1]["state"] != "typing" and s)
    assert got[-1]["state"] == "delivered", got
    rows = [(x["project"], x["result"], x["why"], x.get("late")) for x in _rows(shell)]
    assert rows == [("waity", "unknown", "timeout", None), ("waity", "refused", "dialog", True),
                    ("cfg-agent-fleet", "unknown", "timeout", None), ("cfg-agent-fleet", "refused", "typing", None),
                    ("cfg-agent-fleet", "delivered", None, True)], rows


def test_a_prompt_send_lists_no_late_entry_and_an_unknown_session_still_404s(shell):
    base = shell["base"]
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
