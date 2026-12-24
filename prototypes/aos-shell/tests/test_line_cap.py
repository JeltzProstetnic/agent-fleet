"""CFG-1705 S0 (the owner 2026-12-23, Q-1705-REDESIGN; review docs/research/messaging-review-2026-12-23.md): AFOS cut every chat line
at 2,000 characters without a word (server.py `[:2000]`), so a long line lost its tail (CFG-1692). A line now goes out whole; one
longer than MAX_LINE is refused with the reason, never shortened. Since S3 "out" means into the session's outbox (the file its
hook reads), so the whole line is checked there."""
import json
import urllib.error
import urllib.request

import server
from test_dialog_round import _post, shell, write_round  # noqa: F401 — the fixture: fake driver, no real session
from test_mailbox_server import outbox_texts


def _status(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


LONG = ("word " * 420).strip() + " and the tail end"   # 2,117 characters, the tail is what CFG-1692 lost


def test_a_long_coordinator_line_goes_out_whole(shell):
    shell["trs"][11] = shell["tmp"] / "coord.jsonl"   # the Coordinator's session id: its lines are mail
    write_round(shell["trs"][11], answered=True)
    shell["app"]._cache.pop("sessions", None)
    assert len(LONG) > 2000
    r = _post(shell["base"] + "/api/chat", {"text": LONG})
    assert r["why"] == "queued" and r["sent"] == LONG, {k: (v[:60] if isinstance(v, str) else v) for k, v in r.items()}
    got = outbox_texts(shell["tmp"], "coord")
    assert got == [LONG], [len(g) for g in got]


def test_a_long_session_tab_line_goes_out_whole(shell):
    app = shell["app"]
    write_round(shell["trs"][14], answered=True)
    app._cache.pop("sessions", None)
    r = _post(shell["base"] + "/api/session/waity/send", {"text": LONG})
    assert r["why"] == "queued" and r["sent"] == LONG, {k: (v[:60] if isinstance(v, str) else v) for k, v in r.items()}
    got = outbox_texts(shell["tmp"], "waity")
    assert got == [LONG], [len(g) for g in got]


def test_a_line_over_the_cap_is_refused_with_the_reason_never_cut(shell):
    too_long = "x" * (server.MAX_LINE + 1)
    code, r = _status(shell["base"] + "/api/chat", {"text": too_long})
    assert code == 400 and r["ok"] is False and "too long" in r["error"] and f"{server.MAX_LINE:,}" in r["error"], (code, r)
    code, r = _status(shell["base"] + "/api/session/waity/send", {"text": too_long})
    assert code == 400 and r["ok"] is False and "too long" in r["error"], (code, r)
    assert outbox_texts(shell["tmp"]) == [], "nothing shortened, nothing sent"
