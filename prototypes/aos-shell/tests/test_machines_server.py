"""The server with a second machine (CFG-1321 S1–S3): sessions from two machines in GET /api/fleet-state (every one says where
it runs; the same project on both = two keys), a remote session's view and its card, typing routed to the right machine through
the one seam (the fake runner stands for `ssh … afos-remote.sh`), files copied to that machine's inbox first (`put`), the
read-only case (outside tmux there), the grey case (unreachable), Start it on either machine, and the warning count across
both. The local half is the stub fleet-session.sh of test_dialog_round. No ssh, no real session."""
import json
import os
import stat
import threading
import urllib.error
import urllib.request

import pytest

import server
from aos import machines
from test_dialog_round import FS_STUB, ROUND, write_round
from test_machines import CONFIG, Fake, ran

# the Z8 snapshot's card of a question its hook HOLDS there (CFG-1511: `held`, and the session id the answer verb names)
ASK = {"kind": "ask", "id": "toolu_1", "label": "notes asks", "held": True, "sid": "s-502", "questions": [{"question": "Go?", "header": "Go", "multiSelect": False,
       "options": [{"label": "Yes", "description": "", "preview": None}, {"label": "No", "description": "", "preview": None}]}]}
# the same question when no hook holds it — Claude Code's own picker is up in that console (a snapshot from before CFG-1511 says
# `ask` without `held`; one from after says `ask-console`): read-only here either way
UNHELD = {"kind": "ask", "id": "toolu_1", "label": "notes asks", "questions": ASK["questions"]}
UNHELD_NEW = {"kind": "ask-console", "id": "toolu_1", "label": "notes asks in its console", "questions": ASK["questions"]}
SNAP = {"v": 1, "machine": "z8", "label": "Z8", "host": "z8", "rev": "abc", "at": 1000.0, "errors": [], "sessions": [
    {"project": "lab", "pid": 501, "sid": "501:s-501", "status": "busy", "context": 40, "question": False, "asked_at": None, "persona": "companion",
     "idle_s": None, "confidential": False, "drivable": True, "dialog": None, "size": 10,
     "statusline": {"project": "lab", "status": "busy", "model": "Opus", "context": {"pct": 40, "used_k": None, "size": None, "used_tokens": None}, "week": None, "five": None},
     "ctx": {"pct": 40, "band": "green", "used_k": None, "size": None}},
    {"project": "notes", "pid": 502, "sid": "502:s-502", "status": "waiting", "context": 10, "question": True, "asked_at": 999.0, "persona": None,
     "idle_s": None, "confidential": False, "drivable": True, "dialog": ASK, "statusline": None, "ctx": None, "size": 20},
    {"project": "secret", "pid": 503, "sid": "503:s-503", "status": "busy", "context": 5, "question": False, "asked_at": None, "persona": None,
     "idle_s": None, "confidential": True, "drivable": True, "dialog": None, "statusline": None, "ctx": None, "size": 1},
    {"project": "loose", "pid": 504, "sid": "504:s-504", "status": "idle", "context": 3, "question": False, "asked_at": None, "persona": None,
     "idle_s": 40, "confidential": False, "drivable": False, "dialog": None, "statusline": None, "ctx": None, "size": 2}]}
PROJECTS = ("cfg-agent-fleet", "lab", "notes", "secret", "loose", "life")
INBOX = "/home/user/.local/state/afos/inbox/2026-12-08/0a1b2c3d-"   # where the Z8's put says the file landed


def _view_answer(payload):
    return ran(out=json.dumps({"project": payload["project"], "pid": payload.get("pid"), "kind": payload["kind"], "confidential": False, "size": 9,
                               "messages": [{"role": "user", "text": f"hello from {payload['project']} ({payload['kind']})"}]}))


@pytest.fixture
def two(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE", "AFD_URL", "AFD_TOKEN"):
        monkeypatch.delenv(k, raising=False)
    script = tmp_path / "fs.sh"
    script.write_text(FS_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("STUB", str(tmp_path))
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: busy, pid 11, context 40 %\nlab: idle, pid 12, context 20 %\n")
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config"):
        (fleet / d).mkdir(parents=True)
    (fleet / "setup" / "config" / "fleet-session-confidential.conf").write_text("confidential_parent=secret\n")
    rows = "".join(f"| {n} | P1 | — | `~/{n}` | x | w | code | active | n |\n" for n in PROJECTS)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    for n in PROJECTS:
        (tmp_path / n).mkdir()
    (tmp_path / "machines.json").write_text(json.dumps(CONFIG))
    trs = {12: tmp_path / "lab.jsonl"}
    write_round(trs[12], answered=True)
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(script), remote_session=str(script), machines_file=str(tmp_path / "machines.json"))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    fake = Fake({("z8", "snapshot"): ran(out=json.dumps(SNAP)), ("z8", "view"): _view_answer,
                 ("z8", "put"): lambda p: {"ok": True, "path": INBOX + p["name"], "size": 1},
                 ("z8", "ask.answer"): ran(out=json.dumps({"ok": True}))})   # the askslot CLI there took the answer into the slot
    app.machines.run = fake   # the one seam: `ssh … afos-remote.sh` stands in as this fake
    monkeypatch.setattr(app, "_background", lambda key, ttl, fn: fn())   # the snapshot read, now instead of off the thread
    monkeypatch.setattr(app, "transcript_for", lambda pid: str(trs[pid]) if pid in trs else None)
    monkeypatch.setattr(app, "session_record", lambda pid: {"status": "idle", "sessionId": f"s-{pid}"} if pid == 12 else None, raising=False)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "app": app, "fake": fake}
    httpd.shutdown()


def _get(url):
    try:
        with urllib.request.urlopen(url, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def _calls(two, verb=None):
    return [c for c in two["fake"].calls if verb is None or c[1] == verb]


def _local(two):
    p = two["tmp"] / "calls.log"
    return [l.rstrip("\x1f").split("\x1f") for l in p.read_text().splitlines()] if p.exists() else []


# ---- S1: the fleet state shows both machines, every session with its machine ----
def test_fleet_state_lists_both_machines_sessions_each_with_its_machine_and_counts_them_together(two):
    code, fs = _get(two["base"] + "/api/fleet-state")
    assert code == 200
    s = fs["sessions"]
    print({k: (v["machine"], v["state"], v["reachable"]) for k, v in s.items()})
    assert sorted(k for k in s if s[k]["live"]) == ["cfg-agent-fleet", "lab", "lab@z8", "loose@z8", "notes@z8", "secret@z8"]
    assert s["lab"]["machine"] == "wsl" and s["lab@z8"]["machine"] == "z8", "the same project on both machines = two tabs (Q-1321-2)"
    assert s["cfg-agent-fleet"]["machine"] == "wsl" and s["cfg-agent-fleet"]["reachable"] is True, "a chip on EVERY session (Q-1321-1)"
    c = s["lab@z8"]
    assert c["reachable"] is True and c["drivable"] is True and c["state"] == "working" and c["persona"] == "persona:companion" and c["sid"] == "501:s-501"
    assert c["ctx"]["pct"] == 40 and "_status" not in c, "set_states turned the snapshot's status into the dot's state"
    assert s["notes@z8"]["state"] == "question" and s["notes@z8"]["question"] is True
    assert s["notes@z8"]["persona"] == "persona:coordinator", "no persona read there: the Coordinator, as locally"
    assert s["loose@z8"]["drivable"] is False and s["loose@z8"]["state"] == "idle"
    assert fs["machines"] == {"multi": True, "this": "wsl", "start_default": "wsl",
                              "list": [{"id": "wsl", "label": "WSL", "up": True, "since": None}, {"id": "z8", "label": "Z8", "up": True, "since": None}]}
    assert fs["live_total"] == 6 and fs["live_by_machine"] == {"wsl": 2, "z8": 4}, "the 3–5 warning counts both machines (Q-1321-10)"
    q = [x for x in fs["questions"] if x["project"] == "notes@z8"]
    assert len(q) == 1 and q[0]["kind"] == "ask" and q[0]["dialog"]["id"] == "toolu_1" and q[0]["dialog"]["label"] == "notes asks (Z8)" and q[0]["machine"] == "z8"
    assert q[0]["hue"] is not None, "the project's hue, not the key's"
    comp = [d for d in fs["personas"]["persona:companion"]["dots"] if d.get("project") == "lab@z8"]
    assert comp and comp[0]["state"] == "working", "her dot counts the Z8 session too"
    # the persona names go along, so the Z8 finds the personas by the names they have here: the five roles' (public team)
    assert _calls(two, "snapshot")[0][2] == {"names": {"coordinator": "coordinator", "companion": "companion", "designer": "designer",
                                                       "coder": "coder", "legal advisor": "legal"}}


def test_without_a_machines_file_nothing_changes(tmp_path, monkeypatch):
    script = tmp_path / "fs.sh"
    script.write_text(FS_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("STUB", str(tmp_path))
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: busy, pid 11, context 40 %\n")
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet", fleet_session=str(script))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    assert app.machines.enabled is False, "a test copy never reads ~/.config/afos/machines.json"
    fs = app.fleet_state()
    assert fs["machines"] == {"multi": False} and fs["live_total"] == 1 and fs["live_by_machine"] == {}
    assert "machine" not in fs["sessions"]["cfg-agent-fleet"], "the session entries keep their shape"
    assert app.session_view("cfg-agent-fleet@z8") is None, "an @ means nothing without machines"
    assert app.session_verb("cfg-agent-fleet@z8", "send", {"text": "x"})[0] == 404


# ---- S1: the remote view ----
def test_a_remote_sessions_view_comes_from_the_snapshot_and_the_view_verb(two):
    code, v = _get(two["base"] + "/api/session/lab%40z8")
    assert code == 200, v
    assert v["project"] == "lab" and v["key"] == "lab@z8" and v["machine"] == "z8" and v["machine_label"] == "Z8"
    assert v["reachable"] is True and v["drivable"] is True and v["readonly"] is None and v["confidential"] is False
    assert v["live"]["status"] == "busy" and v["live"]["pid"] == 501 and v["live"]["context"] == 40 and v["live"]["state"] == "working"
    assert v["messages"] == [{"role": "user", "text": "hello from lab (chat)"}] and v["statusline"]["model"] == "Opus"
    assert _calls(two, "view")[-1][2] == {"project": "lab", "pid": 501, "kind": "chat"}
    code, c = _get(two["base"] + "/api/session/lab%40z8?view=console")
    assert c["view"] == "console" and c["messages"][0]["text"] == "hello from lab (console)"
    code, p = _get(two["base"] + "/api/session/notes%40z8")
    assert p["dialog"]["kind"] == "ask" and p["dialog"]["id"] == "toolu_1" and p["dialog"]["machine"] == "z8" and p["live"]["status"] == "waiting"
    n = len(_calls(two, "view"))
    code, s = _get(two["base"] + "/api/session/secret%40z8")
    assert s["confidential"] is True and s["messages"] == [] and len(_calls(two, "view")) == n, "a confidential session: no view asked for, nothing shown"
    code, l = _get(two["base"] + "/api/session/loose%40z8")
    assert l["readonly"] == "outside-tmux" and l["drivable"] is False and l["live"]["status"] == "idle", "Q-1321-7: shown, read-only"
    code, life = _get(two["base"] + "/api/session/life%40z8")
    assert code == 200 and life["live"] is None and life["machine"] == "z8", "a known project with no session there: the tab offers Start it there"
    assert _get(two["base"] + "/api/session/nobody%40z8")[0] == 404 and _get(two["base"] + "/api/session/lab%40mars")[0] == 404
    code, loc = _get(two["base"] + "/api/session/lab")
    assert loc["machine"] == "wsl" and loc["machine_label"] == "WSL" and loc["reachable"] is True and loc["readonly"] is None, "the local view says where it runs too"


# ---- S2: typing routed to the right machine, files put first ----
def test_typing_goes_to_the_sessions_machine_with_the_line_as_the_order(two):
    code, r = _post(two["base"] + "/api/session/lab%40z8/send", {"text": "hi  there"})
    assert code == 200 and r == {"ok": True, "sent": "hi there"}, r
    assert _calls(two, "send")[-1] == ("z8", "send", {"project": "lab", "text": "hi there", "ordered": "hi there"})
    assert not any(c[0] == "send" for c in _local(two)), "nothing typed locally"
    code, r = _post(two["base"] + "/api/session/lab/send", {"text": "local line"})
    from test_mailbox_server import outbox_texts
    assert r["why"] == "queued" and outbox_texts(two["tmp"], "s-12") == ["local line"], (r, "the local twin's line is mail in its outbox here (CFG-1705)")
    assert not any(c[0] == "send" for c in _local(two)), "nothing typed locally"
    assert len(_calls(two, "send")) == 1
    two["fake"].answers[("z8", "send")] = ran(3, "", "fleet-session: refused: pid 501 shows a dialog (ask)")
    code, r = _post(two["base"] + "/api/session/lab%40z8/send", {"text": "x"})
    assert r["ok"] is False and r["why"] == "dialog", r
    log = [json.loads(l) for l in open(os.path.join(two["app"].cfg.state_dir, "chat-sends.jsonl"))]
    # the local line: typed as the free twin's prompt (CFG-1768) — the fixture driver has no nudge verb, so it is refused and parked
    # as mail in the outbox (type-refused, then queued; CFG-1705)
    assert [(x["project"], x["result"]) for x in log if x["result"] not in ("nudged", "nudge-refused", "type-refused")] == \
        [("lab@z8", "delivered"), ("lab", "queued"), ("lab@z8", "refused")], log


def test_files_for_a_remote_session_are_copied_to_its_machines_inbox_first(two):
    data = b"hello attachment\n"
    req = urllib.request.Request(two["base"] + "/api/attach", data=data, headers={"Content-Type": "application/octet-stream", "X-File-Name": "notes.txt"})
    with urllib.request.urlopen(req, timeout=10) as r:
        up = json.loads(r.read())
    assert up["ok"] is True
    code, r = _post(two["base"] + "/api/session/lab%40z8/send", {"text": "read this", "files": [up["ref"]]})
    assert code == 200 and r["ok"] is True, r
    put, send = _calls(two, "put")[-1], _calls(two, "send")[-1]
    assert put[0] == "z8" and put[2]["name"].endswith("notes.txt") and __import__("base64").b64decode(put[2]["data"]) == data
    assert send[2]["text"] == "read this [attached: `" + INBOX + put[2]["name"] + "`]", send[2]
    assert send[2]["ordered"] == send[2]["text"] and r["sent"] == send[2]["text"]
    two["fake"].answers[("z8", "put")] = {"ok": False, "error": "the file is larger than the put cap of 10 bytes"}
    code, r = _post(two["base"] + "/api/session/lab%40z8/send", {"text": "again", "files": [up["ref"]]})
    assert code == 400 and "put cap" in r["error"] and len(_calls(two, "send")) == 1, "a refused copy: the line is not sent"


def test_a_line_to_a_remote_session_whose_hook_holds_a_question_is_refused_here_and_never_typed_over_the_hop(two):
    """CFG-1746: the snapshot says notes@z8 waits at a question its hook HOLDS for AFOS (`held`, `sid`). A line typed into it there
    would reach its prompt hook as a console line and close the question (the 2026-12-24 19:41 bug), so nothing goes over the
    hop: why `dialog` (the page's "answer it in the card, then send your line again"); the answer path (ask.answer) is untouched.
    A remote session without a held question is typed as before — the gate on its machine decides."""
    code, r = _post(two["base"] + "/api/session/notes%40z8/send", {"text": "i will play x4 in a minute"})
    print("to a remote session at a held question:", code, r)
    assert code == 200 and r["ok"] is False and r["why"] == "dialog" and "question" in r["error"], r
    assert not _calls(two, "send") and not _calls(two, "ask.answer"), "nothing typed over the hop, nothing answered"
    log = [json.loads(l) for l in open(os.path.join(two["app"].cfg.state_dir, "chat-sends.jsonl"))]
    assert [(x["project"], x["result"], x["why"]) for x in log] == [("notes@z8", "refused", "dialog")], log
    code, r = _post(two["base"] + "/api/session/lab%40z8/send", {"text": "lab is busy, not asking"})
    assert r["ok"] is True and _calls(two, "send")[-1][2]["project"] == "lab", "a session without a held question is typed as before"


# ---- S3: every question kind over the hop ----
def test_a_held_round_is_answered_declined_and_chatted_about_through_the_slot_over_the_hop_never_typed(two):
    """CFG-1511 (the owner, Q-1503-B5): the card's three ways out go as DATA into the slot the Z8 session's hook holds — `ask.answer`
    with the sid, the id and the body — after the question is read again; the keystroke driver (`answer`) is never run for a
    question, and the chat line travels in the record, not as a second send."""
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_1", "answers": [{"picks": [1], "text": ""}]})
    assert code == 200 and r == {"ok": True}, r
    a = _calls(two, "ask.answer")[-1]
    assert a[0] == "z8" and a[2] == {"sid": "s-502", "id": "toolu_1", "answers": [{"picks": [1], "text": ""}]}, a
    assert _calls(two)[-2][1] == "snapshot", "the question was read again right before the answer went"
    assert not _calls(two, "answer") and not _calls(two, "send"), "no keystroke verb, no send: nothing is typed into the Z8's console"
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_old", "answers": [{"picks": [1], "text": ""}]})
    assert r["ok"] is False and r["why"] == "changed" and len(_calls(two, "ask.answer")) == 1, "a changed id sends nothing"
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_1", "decline": True})
    assert r["ok"] is True and _calls(two, "ask.answer")[-1][2] == {"sid": "s-502", "id": "toolu_1", "decline": True}
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_1", "chat": "tell me  more"})
    assert r["ok"] is True and _calls(two, "ask.answer")[-1][2] == {"sid": "s-502", "id": "toolu_1", "chat": "tell me  more"}
    assert not _calls(two, "send") and not _calls(two, "answer"), "the line is in the record the hook carries to the session — no separate send"
    # what the askslot CLI there says comes back to the card as it is
    two["fake"].answers[("z8", "ask.answer")] = ran(out=json.dumps({"ok": False, "why": "pending", "error": "an answer to this question is already on its way to the session"}))
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_1", "answers": [{"picks": [2], "text": ""}]})
    assert r["ok"] is False and r["why"] == "pending" and "already on its way" in r["error"], r
    two["fake"].answers[("z8", "ask.answer")] = ran(out=json.dumps({"ok": False, "why": "invalid", "error": "question 1: a pick is not one of its 2 options"}))
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_1", "answers": [{"picks": [7], "text": ""}]})
    assert r["ok"] is False and r["why"] == "invalid" and "question 1" in r["error"]
    two["fake"].answers[("z8", "ask.answer")] = {"ok": False, "error": "unknown argument(s): x"}   # the dispatcher refused
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_1", "decline": True})
    assert r["ok"] is False and r["why"] == "hop" and "unknown argument" in r["error"]
    two["fake"].answers[("z8", "ask.answer")] = ran(out=json.dumps({"ok": True}))
    assert len(_calls(two, "answer")) == 0, "still no keystroke verb"
    # the Z8 goes down between the card and the click: nothing sent, the card says so
    two["fake"].down.add("z8")
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_1", "decline": True})
    assert r["ok"] is False and r["why"] in ("changed", "unreachable"), r
    two["fake"].down.discard("z8")
    two["app"]._cache.clear()
    code, fs = _get(two["base"] + "/api/fleet-state")
    two["fake"].down.add("z8")
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_1", "decline": True})
    assert r["ok"] is False and r["why"] == "unreachable" and "Z8" in r["error"] and len(_calls(two, "answer")) == 0
    two["fake"].down.discard("z8")
    two["app"]._cache.clear()
    # a permission dialog on the Z8's screen: read through the hop, answered with answer-dialog (the keystroke driver, as locally)
    two["fake"].answers[("z8", "answer")] = lambda p: ran(0, "pid 502 shows the folder-trust dialog — 2 options, the cursor on 1:\n  1. No, exit\n  2. Yes, I trust this folder\n"
                                                             "answer with: remote-session.sh 502 answer-dialog folder-trust <one number> (x)\n", "") if p["action"] == "dialog" else ran(0, "ok", "")
    snap = json.loads(json.dumps(SNAP))
    snap["sessions"][1]["dialog"] = None
    two["fake"].answers[("z8", "snapshot")] = ran(out=json.dumps(snap))
    two["app"]._cache.clear()
    code, v = _get(two["base"] + "/api/session/notes%40z8")
    assert v["dialog"]["kind"] == "approval" and v["dialog"]["shown"] == "folder-trust" and v["dialog"]["machine"] == "z8", v["dialog"]
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"picks": [2]})
    assert r["ok"] is True and _calls(two, "answer")[-1][2]["args"][:2] == ["folder-trust", "2"] and _calls(two, "answer")[-1][2]["action"] == "answer-dialog"


PERM = {"kind": "permission", "id": "perm-s-502-p9", "label": "notes asks permission", "held": True, "sid": "s-502", "tool": "Bash",
        "what": "echo PROBE > probe.txt", "description": "Write the probe marker", "reason": None, "always": "access to /n for this session", "mode": "default"}


def test_a_permission_request_held_on_the_z8_is_answered_through_its_slot_over_the_hop_never_typed(two):
    """CFG-1542 S4: the Z8 snapshot carries the permission request afd-permission.sh holds there as the card (`held`, `sid`); the
    card's Allow once / Always / Deny go as DATA over the hop (`perm.answer` with the sid, the id and the permission body) after the
    request is read again; answer-dialog is never run for it; a changed or vanished request sends nothing."""
    snap = json.loads(json.dumps(SNAP))
    snap["sessions"][1]["dialog"] = PERM
    two["fake"].answers[("z8", "snapshot")] = ran(out=json.dumps(snap))
    two["fake"].answers[("z8", "perm.answer")] = ran(out=json.dumps({"ok": True}))
    two["app"]._cache.clear()
    code, v = _get(two["base"] + "/api/session/notes%40z8")
    d = v["dialog"]
    assert d["kind"] == "permission" and d["held"] is True and d["machine"] == "z8" and d["label"] == "notes asks permission (Z8)", d
    assert d["tool"] == "Bash" and d["what"] == "echo PROBE > probe.txt" and d["always"] == "access to /n for this session"
    code, fs = _get(two["base"] + "/api/fleet-state")
    assert fs["sessions"]["notes@z8"]["question"] is True
    assert any(q["project"] == "notes@z8" and q["dialog"]["kind"] == "permission" for q in fs.get("questions") or []), "pinned too"
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "perm-s-502-p9", "permission": {"allow": True}})
    assert code == 200 and r == {"ok": True}, r
    a = _calls(two, "perm.answer")[-1]
    assert a[0] == "z8" and a[2] == {"sid": "s-502", "id": "perm-s-502-p9", "permission": {"allow": True}}, a
    assert _calls(two)[-2][1] == "snapshot", "the request was read again right before the answer went"
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "perm-s-502-p9", "permission": {"deny": True, "text": "use tmp"}})
    assert r["ok"] is True and _calls(two, "perm.answer")[-1][2]["permission"] == {"deny": True, "text": "use tmp"}
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "perm-s-502-OLD", "permission": {"allow": True}})
    assert r["ok"] is False and r["why"] == "changed" and len(_calls(two, "perm.answer")) == 2, "a changed id sends nothing"
    assert not _calls(two, "answer") and not _calls(two, "ask.answer"), "never the keystroke driver, never the question verb"
    two["fake"].answers[("z8", "perm.answer")] = ran(out=json.dumps({"ok": False, "why": "changed", "error": "this permission request is no longer held for AFOS on its machine — it was answered in its console or ended; nothing sent"}))
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "perm-s-502-p9", "permission": {"allow": True}})
    assert r["ok"] is False and r["why"] == "changed" and "answered in its console" in r["error"], "the CLI's own refusal comes back as it is"
    snap["sessions"][1]["dialog"] = None
    two["fake"].answers[("z8", "snapshot")] = ran(out=json.dumps(snap))
    two["app"]._cache.clear()
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "perm-s-502-p9", "permission": {"allow": True}})
    assert r["ok"] is False and r["why"] == "changed", "the request is gone from the snapshot: nothing sent"


def test_a_question_no_hook_holds_on_the_z8_is_read_only_here_and_every_answer_is_refused(two):
    """CFG-1511 binds the remote card to the slot as CFG-1503 bound the local one: a question the Z8's hook does not hold —
    its transcript's open round in a snapshot from before this change (`ask`, no `held`) or after it (`ask-console`), or a
    picker read off its screen — is Claude Code's own picker in that console: shown, never answered from here, nothing typed."""
    for unheld in (UNHELD, UNHELD_NEW):
        snap = json.loads(json.dumps(SNAP))
        snap["sessions"][1]["dialog"] = unheld
        two["fake"].answers[("z8", "snapshot")] = ran(out=json.dumps(snap))
        two["app"]._cache.clear()
        code, v = _get(two["base"] + "/api/session/notes%40z8")
        d = v["dialog"]
        assert d["kind"] == "ask-console" and d["id"] == "toolu_1" and d["machine"] == "z8" and "held" not in d, d
        assert d["questions"][0]["options"][0]["label"] == "Yes" and d["label"] == "notes asks in its console (Z8)"
        code, fs = _get(two["base"] + "/api/fleet-state")
        q = [x for x in fs["questions"] if x["project"] == "notes@z8"]
        assert len(q) == 1 and q[0]["kind"] == "ask-console" and q[0]["dialog"]["kind"] == "ask-console", "the pinned card too"
        n = len(_calls(two))
        for body in ({"id": "toolu_1", "answers": [{"picks": [1], "text": ""}]}, {"id": "toolu_1", "decline": True}, {"id": "toolu_1", "chat": "x"}):
            code, r = _post(two["base"] + "/api/session/notes%40z8/answer", body)
            assert code == 200 and r["ok"] is False and r["why"] == "console" and "not held" in r["error"], r
        assert not _calls(two, "answer") and not _calls(two, "ask.answer") and not _calls(two, "send"), "nothing over the hop but the fresh snapshot"
        assert all(c[1] == "snapshot" for c in _calls(two)[n:])
    # a question read off the Z8's SCREEN (no transcript card in the snapshot): read-only too, and a pick for it is refused
    snap = json.loads(json.dumps(SNAP))
    snap["sessions"][1]["dialog"] = None
    two["fake"].answers[("z8", "snapshot")] = ran(out=json.dumps(snap))
    two["fake"].answers[("z8", "answer")] = lambda p: ran(0, "pid 502 shows an AskUserQuestion — 2 options, the cursor on 1:\n  1. Yes\n  2. No\n  the question: Go?\n"
                                                             "answer with: remote-session.sh 502 answer <one number> | answer text \"<line>\" (x)\n", "") if p["action"] == "dialog" else ran(0, "ok", "")
    two["app"]._cache.clear()
    code, v = _get(two["base"] + "/api/session/notes%40z8")
    d = v["dialog"]
    assert d["kind"] == "ask-console" and d["machine"] == "z8" and d["questions"][0]["question"] == "Go?" and d["questions"][0]["options"][1]["label"] == "No", d
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"picks": [1]})
    assert r["ok"] is False and r["why"] == "console", r
    assert all(c[2]["action"] == "dialog" for c in _calls(two, "answer")), "the screen was read, never typed into"


def test_a_held_question_of_a_session_outside_tmux_is_answerable_the_slot_needs_no_pane(two):
    """CFG-1511 review R1: the slot path types nothing, so a Z8 session that runs OUTSIDE tmux (read-only for lines and screen
    dialogs, Q-1321-7) still takes the card's answers, Decline and chat for a question its hook holds; its typed line and a
    screen dialog's pick stay refused as `readonly`."""
    snap = json.loads(json.dumps(SNAP))
    loose = snap["sessions"][3]
    loose.update(status="waiting", question=True, dialog=dict(ASK, label="loose asks", sid="s-504"))
    two["fake"].answers[("z8", "snapshot")] = ran(out=json.dumps(snap))
    two["app"]._cache.clear()
    code, v = _get(two["base"] + "/api/session/loose%40z8")
    assert v["readonly"] == "outside-tmux" and v["drivable"] is False and v["dialog"]["kind"] == "ask" and v["dialog"]["held"] is True, v["dialog"]
    code, r = _post(two["base"] + "/api/session/loose%40z8/answer", {"id": "toolu_1", "answers": [{"picks": [2], "text": ""}]})
    assert code == 200 and r == {"ok": True}, r
    assert _calls(two, "ask.answer")[-1][2] == {"sid": "s-504", "id": "toolu_1", "answers": [{"picks": [2], "text": ""}]}
    code, r = _post(two["base"] + "/api/session/loose%40z8/answer", {"id": "toolu_1", "decline": True})
    assert r == {"ok": True} and _calls(two, "ask.answer")[-1][2] == {"sid": "s-504", "id": "toolu_1", "decline": True}
    code, r = _post(two["base"] + "/api/session/loose%40z8/answer", {"id": "toolu_1", "chat": "why?"})
    assert r == {"ok": True} and _calls(two, "ask.answer")[-1][2] == {"sid": "s-504", "id": "toolu_1", "chat": "why?"}
    code, r = _post(two["base"] + "/api/session/loose%40z8/answer", {"picks": [1]})
    assert r["ok"] is False and r["why"] == "readonly", "a screen dialog's pick is typed: the pane is needed"
    code, r = _post(two["base"] + "/api/session/loose%40z8/send", {"text": "a line"})
    assert r["ok"] is False and r["why"] == "readonly" and not _calls(two, "send") and not _calls(two, "answer"), "a line is typed: refused as before"


def test_the_pages_heartbeat_and_pagehide_beacon_reach_the_z8_so_its_hook_holds_questions_for_this_card(two):
    """CFG-1511: afd-ask.sh on the Z8 holds a question only while ITS .afos is young; the AFOS page's polls here beat it over the
    hop (`ask.beat`, at most every machines.BEAT_EVERY s per machine), and the pagehide beacon forwards as `ask.gone` — after
    which the next poll beats again at once."""
    _get(two["base"] + "/api/fleet-state")
    _get(two["base"] + "/api/fleet-state")
    _get(two["base"] + "/api/session/lab%40z8")
    assert [c for c in _calls(two, "ask.beat")] == [("z8", "ask.beat", {})], "one beat for three polls: throttled per machine"
    req = urllib.request.Request(two["base"] + "/api/afos-alive", data=b'{"gone":true}', headers={"Content-Type": "text/plain"})
    with urllib.request.urlopen(req, timeout=10) as r:
        assert json.loads(r.read())["gone"] is True
    assert _calls(two, "ask.gone") == [("z8", "ask.gone", {})]
    _get(two["base"] + "/api/fleet-state")
    assert len(_calls(two, "ask.beat")) == 2, "the first poll after a gone beats at once (no 30 s gap for a reloaded page)"
    assert all(c[1] in ("snapshot", "view", "ask.beat", "ask.gone") for c in _calls(two)), "nothing else went over the hop"


# ---- read-only, unreachable, start ----
def test_a_session_outside_tmux_is_read_only_and_an_unreachable_machine_greys_its_tabs(two):
    code, r = _post(two["base"] + "/api/session/loose%40z8/send", {"text": "x"})
    assert r["ok"] is False and r["why"] == "readonly" and "terminal" in r["error"] and not _calls(two, "send"), "Q-1321-7"
    code, r = _post(two["base"] + "/api/session/loose%40z8/answer", {"picks": [1]})
    assert r["ok"] is False and r["why"] == "readonly" and not _calls(two, "answer"), "a screen dialog's pick needs the pane"
    two["fake"].down.add("z8")
    two["app"]._cache.clear()
    code, fs = _get(two["base"] + "/api/fleet-state")
    s = fs["sessions"]
    assert "lab@z8" in s and s["lab@z8"]["live"] is True and s["lab@z8"]["reachable"] is False, "its tabs stay, grey (Q-1321-3)"
    z = fs["machines"]["list"][1]
    assert z["up"] is False and isinstance(z["since"], float) and "No route" in z["why"]
    code, v = _get(two["base"] + "/api/session/lab%40z8")
    assert v["reachable"] is False and v["readonly"] == "unreachable" and v["messages"] == [], "no view asked while it is down"
    code, r = _post(two["base"] + "/api/session/lab%40z8/send", {"text": "x"})
    assert r["ok"] is False and r["why"] == "unreachable" and not _calls(two, "send")
    two["fake"].down.discard("z8")
    two["app"]._cache.clear()
    code, fs = _get(two["base"] + "/api/fleet-state")
    assert fs["sessions"]["lab@z8"]["reachable"] is True and fs["machines"]["list"][1]["up"] is True


def test_start_it_goes_to_the_picked_machine_default_by_config(two):
    code, r = _post(two["base"] + "/api/session/life/start", {"machine": "z8"})
    assert code == 200 and r == {"ok": True, "machine": "z8"}, r
    assert _calls(two, "start")[-1] == ("z8", "start", {"project": "life", "ordered": "start life on Z8 (clicked in aos-shell)"})
    code, r = _post(two["base"] + "/api/session/life/start", {})
    assert r["ok"] is True and ["start", "life", "--ordered", "start life (clicked in aos-shell)"] in _local(two), "no pick: the default (WSL for now)"
    assert len(_calls(two, "start")) == 1
    code, r = _post(two["base"] + "/api/session/life%40z8/start", {})
    assert _calls(two, "start")[-1][2]["project"] == "life" and len(_calls(two, "start")) == 2, "a tab of that machine starts there"
    code, r = _post(two["base"] + "/api/session/life/start", {"machine": "mars"})
    assert r["ok"] is True and len(_calls(two, "start")) == 2, "an unknown machine falls back to the default"
    two["app"].machines.cfg["start_default"] = "z8"   # after the move (Q-1321-6)
    code, r = _post(two["base"] + "/api/session/life/start", {})
    assert len(_calls(two, "start")) == 3 and _get(two["base"] + "/api/fleet-state")[1]["machines"]["start_default"] == "z8"
