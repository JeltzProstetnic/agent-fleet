"""CFG-1366 (live evidence 2026-12-08: a line the user sent from AFOS between 13:57:38 and 13:59:11 never reached the typing gate —
remote-session.log has no entry for it — and AFOS logged nothing): every outcome of a chat send is one line in
state/chat-sends.jsonl (0600) — time, project, result, why, the first 40 characters — and a send that fails inside AFOS answers
500 with the reason instead of vanishing. The session layer is the fake fleet client of test_dialog_round's shell."""
import json
import os
import stat
import urllib.error
import urllib.request

from test_dialog_round import _post, shell, write_round  # noqa: F401 — the fixture: fake driver, no real session


def _log(sh):
    p = os.path.join(sh["app"].cfg.state_dir, "chat-sends.jsonl")
    return p, [json.loads(l) for l in open(p, encoding="utf-8")] if os.path.exists(p) else []


def _post_status(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def test_every_chat_send_outcome_is_logged_and_a_failure_inside_afos_answers_500(shell, monkeypatch):
    app, base = shell["app"], shell["base"]
    r = _post(base + "/api/chat", {"text": "make the team smaller, and a lot more words after it"})
    assert r["pending"] is True, r
    real = app.fleet_client.deliver
    monkeypatch.setattr(app.fleet_client, "deliver", lambda text, late=None: {"ok": False, "why": "dialog", "rc": 3, "detail": "a question"})
    assert _post(base + "/api/chat", {"text": "second"})["waiting"] is True
    monkeypatch.setattr(app.fleet_client, "deliver", lambda text, late=None: {"ok": False, "why": "not-running", "rc": 2, "detail": "gone"})
    assert "pending" not in _post(base + "/api/chat", {"text": "third"})

    def boom(text, late=None):
        raise RuntimeError("the driver blew up")
    monkeypatch.setattr(app.fleet_client, "deliver", boom)
    code, r = _post_status(base + "/api/chat", {"text": "fourth"})
    assert code == 500 and r["ok"] is False and "RuntimeError" in r["error"], (code, r)
    monkeypatch.setattr(app.fleet_client, "deliver", real)
    write_round(shell["trs"][14], answered=True)   # waity's question answered: a line to a waiting session is held, not typed (CFG-1471)
    app._cache.pop("sessions", None)
    assert _post(base + "/api/session/waity/send", {"text": "to waity"})["ok"] is True
    path, rows = _log(shell)
    assert [(x["project"], x["result"], x["why"], x["text"]) for x in rows] == [
        ("cfg-agent-fleet", "delivered", None, "make the team smaller, and a lot more wo"),   # 40 characters
        ("cfg-agent-fleet", "refused", "dialog", "second"),
        ("cfg-agent-fleet", "refused", "not-running", "third"),
        ("cfg-agent-fleet", "error", "RuntimeError: the driver blew up", "fourth"),
        ("waity", "delivered", None, "to waity"),
    ], rows
    assert all(len(x["t"]) == 19 and x["t"][10] == "T" for x in rows), rows
    assert stat.S_IMODE(os.stat(path).st_mode) == 0o600
