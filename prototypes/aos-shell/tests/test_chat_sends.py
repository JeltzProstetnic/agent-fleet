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
    """Since CFG-1705 a line is mail: the outcomes are queued (what it waits on), refused (no session, no session id yet, a
    /logout line), error (a failure inside AFOS: 500 with the reason, never a dropped line) — and later delivered / dup."""
    app, base = shell["app"], shell["base"]
    shell["trs"][11] = shell["tmp"] / "coord.jsonl"   # the Coordinator has a session id: its lines are mail
    write_round(shell["trs"][11], answered=True)
    r = _post(base + "/api/chat", {"text": "make the team smaller, and a lot more words after it"})
    assert r["ok"] is False and r["why"] == "queued" and "pending" not in r, r
    del shell["trs"][11]   # no transcript and no record: its session id is not known yet
    app._cache.pop("sessions", None)
    r = _post(base + "/api/chat", {"text": "second"})
    assert "pending" not in r and "session id is not known yet" in r["reply"], r
    (shell["tmp"] / "list.txt").write_text("waity: busy, pid 14, context 30 %\n")   # the Coordinator is not running
    app._cache.pop("sessions", None)
    r = _post(base + "/api/chat", {"text": "third"})
    assert "pending" not in r and "not running" in r["reply"], r

    def boom(*a, **k):
        raise RuntimeError("the outbox blew up")
    take_id, app.mailbox.take_id = app.mailbox.take_id, boom
    code, r = _post_status(base + "/api/chat", {"text": "fourth"})
    assert code == 500 and r["ok"] is False and "RuntimeError" in r["error"], (code, r)
    app.mailbox.take_id = take_id
    write_round(shell["trs"][14], answered=True)   # waity's question answered; it is busy: the line is mail — queued for its hook (CFG-1705 S3)
    app._cache.pop("sessions", None)
    r = _post(base + "/api/session/waity/send", {"text": "to waity"})
    assert r["ok"] is False and r["why"] == "queued" and r["label"] == "queued — busy", r
    path, rows = _log(shell)
    assert [(x["project"], x["result"], x["why"], x["text"]) for x in rows] == [
        ("cfg-agent-fleet", "queued", "busy", "make the team smaller, and a lot more wo"),   # 40 characters
        ("cfg-agent-fleet", "refused", "other", "second"),
        ("cfg-agent-fleet", "refused", "not-running", "third"),
        ("cfg-agent-fleet", "error", "RuntimeError: the outbox blew up", "fourth"),
        ("waity", "queued", "busy", "to waity"),
    ], rows
    assert all(x.get("send") for x in rows if x["result"] != "error"), "every send row names its id (CFG-1705 S1)"
    assert all(len(x["t"]) == 19 and x["t"][10] == "T" for x in rows), rows
    assert stat.S_IMODE(os.stat(path).st_mode) == 0o600


def test_a_logout_refusal_reaches_the_page_with_its_reason(shell):
    """CFG-1547: a /logout line (or a slash prefix the command menu completes to it) reaches no session in any form — typed
    before, and since CFG-1705 not as mail either (aos/fleet.py logout_line, the one rule). A session tab's send answers `why:
    "logout"` with the reason as `error` (the page shows WHY instead of "not delivered — is the session running?"); the
    Coordinator chat's answer carries the reason in its reply. Both are logged as refused/logout; nothing enters an outbox."""
    base = shell["base"]
    from aos.fleet import LOGOUT_MSG
    write_round(shell["trs"][14], answered=True)
    shell["app"]._cache.pop("sessions", None)
    r = _post(base + "/api/session/waity/send", {"text": "/logout"})
    assert r["ok"] is False and r["why"] == "logout" and r["error"] == LOGOUT_MSG, r
    r = _post(base + "/api/chat", {"text": "/logou"})
    assert "pending" not in r and LOGOUT_MSG in r["reply"], r
    _, rows = _log(shell)
    assert [(x["result"], x["why"], x["text"]) for x in rows[-2:]] == [("refused", "logout", "/logout"), ("refused", "logout", "/logou")], rows[-2:]
    assert not (shell["tmp"] / ".afd-msgs" / ".lines").exists(), "nothing entered any outbox"
