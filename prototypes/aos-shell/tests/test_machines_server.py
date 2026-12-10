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

ASK = {"kind": "ask", "id": "toolu_1", "label": "notes asks", "questions": [{"question": "Go?", "header": "Go", "multiSelect": False,
       "options": [{"label": "Yes", "description": "", "preview": None}, {"label": "No", "description": "", "preview": None}]}]}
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
                 ("z8", "put"): lambda p: {"ok": True, "path": INBOX + p["name"], "size": 1}})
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
    assert r["ok"] is True and ["send", "lab", "local line", "--ordered", "local line"] in _local(two), "the local twin still goes to the local script"
    assert len(_calls(two, "send")) == 1
    two["fake"].answers[("z8", "send")] = ran(3, "", "fleet-session: refused: pid 501 shows a dialog (ask)")
    code, r = _post(two["base"] + "/api/session/lab%40z8/send", {"text": "x"})
    assert r["ok"] is False and r["why"] == "dialog", r
    log = [json.loads(l) for l in open(os.path.join(two["app"].cfg.state_dir, "chat-sends.jsonl"))]
    assert [(x["project"], x["result"]) for x in log] == [("lab@z8", "delivered"), ("lab", "delivered"), ("lab@z8", "refused")]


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


# ---- S3: every question kind over the hop ----
def test_an_answer_round_is_checked_against_the_fresh_question_and_typed_through_the_hop(two):
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_1", "answers": [{"picks": [1], "text": ""}]})
    assert code == 200 and r == {"ok": True}, r
    a = _calls(two, "answer")[-1]
    assert a[0] == "z8" and a[2]["pid"] == 502 and a[2]["action"] == "answer" and a[2]["args"][:3] == ["1", "question", "Go?"] and a[2]["args"][3] == "--ordered"
    assert _calls(two)[-2][1] == "snapshot", "the question was read again right before typing"
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_old", "answers": [{"picks": [1], "text": ""}]})
    assert r["ok"] is False and r["why"] == "changed" and len(_calls(two, "answer")) == 1, "a changed id types nothing"
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_1", "decline": True})
    assert r["ok"] is True and _calls(two, "answer")[-1][2]["action"] == "decline"
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_1", "chat": "tell me more"})
    assert r["ok"] is True and _calls(two, "answer")[-1][2]["action"] == "chat-about"
    assert _calls(two, "send")[-1][2] == {"project": "notes", "text": "tell me more", "ordered": "tell me more"}, "then the line, as locally"
    two["fake"].answers[("z8", "answer")] = ran(3, "", "remote-session: pid 502's screen asks 'Other?', not the pinned 'Go?' — nothing typed")
    code, r = _post(two["base"] + "/api/session/notes%40z8/answer", {"id": "toolu_1", "answers": [{"picks": [2], "text": ""}]})
    assert r["ok"] is False and r["why"] == "driver" and "not the pinned" in r["error"]
    # a permission dialog on the Z8's screen: read through the hop, answered with answer-dialog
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


# ---- read-only, unreachable, start ----
def test_a_session_outside_tmux_is_read_only_and_an_unreachable_machine_greys_its_tabs(two):
    code, r = _post(two["base"] + "/api/session/loose%40z8/send", {"text": "x"})
    assert r["ok"] is False and r["why"] == "readonly" and "terminal" in r["error"] and not _calls(two, "send"), "Q-1321-7"
    code, r = _post(two["base"] + "/api/session/loose%40z8/answer", {"id": "x", "answers": []})
    assert r["ok"] is False and r["why"] == "readonly"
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
