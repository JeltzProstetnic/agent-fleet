"""CFG-1705 S0 (the owner 2026-12-23, Q-1705-REDESIGN; review docs/research/messaging-review-2026-12-23.md): AFOS cut every chat line
at 2,000 characters without a word (server.py `[:2000]`), so a long line lost its tail (CFG-1692). A line now goes out whole; one
longer than MAX_LINE is refused with the reason, never shortened."""
import json
import urllib.error
import urllib.request

import server
from aos import fleet
from test_dialog_round import _post, shell, write_round  # noqa: F401 — the fixture: fake driver, no real session


def _status(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def _record(app, monkeypatch):
    got = []

    def deliver(text, late=None):
        got.append(text)
        return {"ok": True, "why": None, "rc": 0, "detail": ""}
    monkeypatch.setattr(app.fleet_client, "deliver", deliver)
    monkeypatch.setattr(fleet.FleetClient, "deliver", lambda self, text, late=None: deliver(text, late))   # a session tab's own client
    return got


LONG = ("word " * 420).strip() + " and the tail end"   # 2,117 characters, the tail is what CFG-1692 lost


def test_a_long_coordinator_line_goes_out_whole(shell, monkeypatch):
    got = _record(shell["app"], monkeypatch)
    assert len(LONG) > 2000
    _post(shell["base"] + "/api/chat", {"text": LONG})
    assert got and LONG in got[0], [len(g) for g in got]


def test_a_long_session_tab_line_goes_out_whole(shell, monkeypatch):
    app = shell["app"]
    got = _record(app, monkeypatch)
    write_round(shell["trs"][14], answered=True)
    app._cache.pop("sessions", None)
    r = _post(shell["base"] + "/api/session/waity/send", {"text": LONG})
    assert r["ok"] is True, r
    assert got and LONG in got[0], [len(g) for g in got]


def test_a_line_over_the_limit_is_refused_with_its_reason_never_cut(shell, monkeypatch):
    got = _record(shell["app"], monkeypatch)
    code, r = _status(shell["base"] + "/api/chat", {"text": "x" * (server.MAX_LINE + 1)})
    assert code == 400 and r["ok"] is False and "too long" in r["error"], (code, r)
    assert got == []


def test_a_body_over_the_limit_is_refused_whole_never_read_in_part(shell):
    code, r = _status(shell["base"] + "/api/chat", {"text": "x" * (server.MAX_JSON_BODY + 10)})
    assert code == 413 and r["ok"] is False and "too large" in r["error"], (code, r)
