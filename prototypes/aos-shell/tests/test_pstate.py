"""CFG-1289 (UN-122): each persona's sessions, accumulated. The DEV: "the accumulated session state of each persona must be
reflected in the ui … colored dots mark the number of sessions with them active, with color coded states".

The server side: which persona a session belongs to (Q-1289, whose session: the persona answering there now — the bold name
the latest reply opens with, before that the PERSONA the SessionStart hook injected, else the Coordinator), each session's
state from the signals the shell already reads (CFG-1259/1270 session states, CFG-1283's transcript question, CFG-1284's GPU
lease queue), the dots per persona in GET /api/fleet-state, a persona on its own brain with a dot for that brain (UN-102),
and the AFOS logo (Q-1289-LOGO: built-in marks, an upload, the badge's place) in state/. Nothing here reaches a real session
or file of the user's. The owner overlay's members and brains are tests/test_owner_pstate.py.
"""
import json
import stat
import threading
import time
import urllib.error
import urllib.request

import pytest

import server
from aos import pstate

STUB = """#!/usr/bin/env bash
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  *) exit 2 ;;
esac
"""
HOOK = {"type": "user", "isMeta": True, "attachment": {"type": "hook_success", "hookName": "SessionStart:startup", "content":
        "Kept 8 blocks\n{\"hookSpecificOutput\": {\"hookEventName\": \"SessionStart\", \"additionalContext\": "
        "\"HOSTNAME: X | TIME: 21:04 DOW: 5 | PERSONA: %s | SESSION_CONTEXT: blank\"}}"}}


def hook(name):
    h = json.loads(json.dumps(HOOK))
    h["attachment"]["content"] = h["attachment"]["content"] % name
    return h


def reply(text, ts="2026-12-04T20:00:00.000Z"):
    return {"type": "assistant", "timestamp": ts, "message": {"content": [{"type": "text", "text": text}]}}


def user(text):
    return {"type": "user", "message": {"content": text}}


def ask(ts, qid="toolu_q1", answered=False):
    out = [{"type": "assistant", "timestamp": ts, "message": {"content": [
        {"type": "tool_use", "id": qid, "name": "AskUserQuestion", "input": {"questions": [
            {"question": "Ship it?", "header": "Ship", "options": [{"label": "Yes"}, {"label": "No"}]}]}}]}}]
    if answered:
        out.append({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": qid, "content": "Yes"}]}})
    return out


def write(path, *events):
    path.write_text("\n".join(json.dumps(e) for e in events) + "\n")


NAMES = {"coordinator": "coordinator", "companion": "companion", "kai": "coder", "legal": "legal"}
AT_21 = 1796418000.0   # 2026-12-04T21:00:00Z


# ---- which persona answers in a session (Q-1289, whose session) ----
def test_the_persona_of_a_session_is_the_bold_name_its_latest_reply_opens_with(tmp_path):
    t = tmp_path / "t.jsonl"
    write(t, hook("Coordinator"), user("hi"), reply("**Coordinator** — on it."), user("I am done"), reply("**Companion** — long day, hm?"))
    assert pstate.scan(str(t), NAMES)["persona"] == "companion"
    write(t, hook("Coordinator"), user("hi"), reply("**Companion** — long day, hm?"), user("ok"), reply("**Coordinator** — back to work."))
    assert pstate.scan(str(t), NAMES)["persona"] == "coordinator", "the dot goes back to the Coordinator after the Companion spoke"
    # a renamed persona (persona-names.json: coder → Kai) is found by the name the user gave
    write(t, hook("Coordinator"), user("fix"), reply("**Kai** — the fix is in."))
    assert pstate.scan(str(t), NAMES)["persona"] == "coder"
    # bold text that is not a persona's name does not move the dot; a reply with tool calls only neither
    write(t, hook("Companion"), user("hi"), reply("**Companion** — hi"), user("x"), reply("**Important:** read this"),
          {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "ls"}}]}})
    assert pstate.scan(str(t), NAMES)["persona"] == "companion"


def test_before_any_bold_reply_the_hooks_persona_counts_then_nobody(tmp_path):
    t = tmp_path / "t.jsonl"
    write(t, hook("Companion"), user("hi"), reply("Working on it."))
    assert pstate.scan(str(t), NAMES)["persona"] == "companion"
    # the CLAUDE.md text quoting "PERSONA: <name>" is not the hook's injection
    write(t, user("the hook injects `PERSONA: <name>` into additionalContext"), reply("Noted."))
    assert pstate.scan(str(t), NAMES)["persona"] is None, "the server falls back to the default persona (the Coordinator)"
    write(t, hook("Nobody"), reply("hi"))
    assert pstate.scan(str(t), NAMES)["persona"] is None, "an unknown name is nobody here"
    assert pstate.scan(str(tmp_path / "missing.jsonl"), NAMES) == {"persona": None, "asked_at": None}
    assert pstate.scan(None, NAMES) == {"persona": None, "asked_at": None}


def test_scan_tells_when_the_open_question_was_asked(tmp_path):
    t = tmp_path / "t.jsonl"
    write(t, hook("Coordinator"), user("go"), *ask("2026-12-04T21:00:00.000Z"))
    s = pstate.scan(str(t), NAMES)
    assert s["asked_at"] == pstate.when("2026-12-04T21:00:00.000Z") and s["asked_at"] == AT_21, s
    write(t, hook("Coordinator"), user("go"), *ask("2026-12-04T21:00:00.000Z", answered=True))
    assert pstate.scan(str(t), NAMES)["asked_at"] is None, "an answered round is no question"
    # two open rounds (one abandoned): the oldest is the one waited on longest
    write(t, hook("Coordinator"), *ask("2026-12-04T21:00:00.000Z", "toolu_a"), *ask("2026-12-04T21:05:00.000Z", "toolu_b"))
    assert pstate.scan(str(t), NAMES)["asked_at"] == pstate.when("2026-12-04T21:00:00.000Z")
    assert pstate.when(None) is None and pstate.when("garbage") is None and pstate.when("2026-12-04T21:00:00Z") == AT_21


# ---- a session's state from the signals the shell has (Q-1289-COLOURS; the urgency order Q-1289-ONEDOT) ----
def test_a_sessions_state_from_its_signals_and_the_urgency_order():
    st = pstate.session_state
    assert st("idle") == "idle" and st("busy") == "working" and st("shell") == "idle" and st("waiting") == "question"
    assert st("busy", question=True) == "question", "an open question in the transcript counts while the record still says busy"
    assert st("idle", gpu=True) == "gpu" and st("busy", gpu=True) == "gpu", "waiting in AFD's GPU queue: blinking blue"
    assert st("busy", restarting=True) == "restarting", "the automatic cls runs: the session clears and starts again"
    assert st("idle", failed="voice-batch exited 2") == "error" and st("idle", question=True, failed="x") == "error", "error wins"
    assert st("idle", question=True, gpu=True) == "question", "a question outranks the GPU queue"
    assert st(None) == "off" and st("") == "off"
    assert pstate.URGENCY == ("error", "question", "gpu", "restarting", "working", "idle", "off", "unloaded")
    assert [pstate.rank(s) for s in pstate.URGENCY] == list(range(8)) and pstate.rank("nonsense") == 8


def test_a_brain_dot_for_a_persona_on_her_own_brain():
    bs = pstate.brain_state
    # LM Studio (aos/lmstudio.py states): off/disabled = the model is not loaded (grey hollow), waiting = the GPU queue,
    # starting/loading = working, ready = idle (working while an answer is on its way), error/unreachable = error
    assert bs("off") == "unloaded" and bs("disabled") == "unloaded"
    assert bs("waiting") == "gpu" and bs("starting") == "working" and bs("loading") == "working"
    assert bs("ready") == "idle" and bs("ready", busy=True) == "working"
    assert bs("error") == "error" and bs("unreachable") == "error"
    # a cloud brain (Perplexity) has no probe: idle, working while she answers
    assert bs(None) == "idle" and bs(None, busy=True) == "working"
    # the Z8 (aos/endpoint.py, CFG-1297): not set up or not answering = grey hollow (freed for another project's job, or
    # starting), a refused key = error, serving = idle / working. Q-LOCAL-ON: no Coordinator is ever "off" — brain_state knows
    # no such switch any more
    assert bs("unset") == "unloaded" and bs("off") == "unloaded" and bs("refused") == "error" and bs("ready", busy=True) == "working"
    import inspect
    assert "off" not in inspect.signature(bs).parameters


# ---- the server: GET /api/fleet-state carries each session's persona and state and the dots per persona ----
@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    script = tmp_path / "fs.sh"
    script.write_text(STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\nlife: busy, pid 21, context 55 %\n"
                                       "waity: busy, pid 14, context 30 %\nhushed: idle, pid 31, context 12 %\n")
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "setup" / "config" / "fleet-session-confidential.conf").write_text("confidential_root=~/hushed\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| life | P1 | — | `~/life` | x | w | code | active | n |\n| waity | P1 | — | `~/w` | x | w | code | active | n |\n"
        "| hushed | P2 | — | `~/hushed` | x | w | code | active | n |\n")
    for d in ("c", "life", "w", "hushed"):
        (tmp_path / d).mkdir()
    trs = {11: tmp_path / "coord.jsonl", 21: tmp_path / "life.jsonl", 14: tmp_path / "waity.jsonl", 31: tmp_path / "hushed.jsonl"}
    write(trs[11], hook("Coordinator"), user("plan"), reply("**Coordinator** — planned."))
    write(trs[21], hook("Coordinator"), user("I am tired"), reply("**Companion** — then rest a while."))
    write(trs[14], hook("Coordinator"), user("ship?"), reply("**Coordinator** — one question."), *ask("2026-12-04T21:00:00.000Z"))
    write(trs[31], hook("Coordinator"), user("x"), reply("ok"))
    records = {11: {"status": "idle", "sessionId": "s-coord"}, 21: {"status": "busy", "sessionId": "s-life"},
               14: {"status": "busy", "sessionId": "s-waity"}, 31: {"status": "idle", "sessionId": "s-sec"}}
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(script), remote_session=str(script))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "session_record", lambda pid: records.get(pid), raising=False)
    monkeypatch.setattr(app, "transcript_for", lambda pid: str(trs[pid]) if pid in trs else None)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "app": app, "trs": trs, "records": records, "cfg": cfg}
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def _post(url, body, ctype="application/json", raw=None, extra=None):
    data = raw if raw is not None else json.dumps(body).encode()
    req = urllib.request.Request(url, data=data, headers={"Content-Type": ctype, **(extra or {})})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def dots(fs, pid):
    return fs["personas"][pid]["dots"]


def test_fleet_state_names_each_sessions_persona_and_state_and_the_dots_per_persona(desk):
    fs = _get(desk["base"] + "/api/fleet-state")
    s = fs["sessions"]
    assert {n: (x["persona"], x["state"]) for n, x in s.items()} == {
        "cfg-agent-fleet": ("persona:coordinator", "idle"), "life": ("persona:companion", "working"),
        "waity": ("persona:coordinator", "question"), "hushed": ("persona:coordinator", "idle")}, s
    assert s["waity"]["asked_at"] == AT_21 and s["life"]["asked_at"] is None
    # the Coordinator's dots: one per session it answers in, the most urgent first (Q-1289-OVERFLOW); the Companion's: the one
    # she speaks in
    b = dots(fs, "persona:coordinator")
    assert [(d["project"], d["state"]) for d in b] == [("waity", "question"), ("cfg-agent-fleet", "idle"), ("hushed", "idle")], b
    assert b[0]["since"] == AT_21 and b[0]["kind"] == "session"
    assert [(d["project"], d["state"]) for d in dots(fs, "persona:companion")] == [("life", "working")]
    # every persona on this desktop has an entry, even with no session (the strip draws no dots then): the public team's five
    assert set(fs["personas"]) == {"persona:coordinator", "persona:companion", "persona:designer", "persona:coder", "persona:legal"}
    assert dots(fs, "persona:designer") == []
    assert fs["urgency"] == list(pstate.URGENCY)


def test_the_dot_moves_to_the_companion_while_she_speaks_and_back(desk):
    app, trs = desk["app"], desk["trs"]
    write(trs[11], hook("Coordinator"), user("plan"), reply("**Coordinator** — planned."), user("ugh"), reply("**Companion** — breathe."))
    app._cache.clear()
    fs = _get(desk["base"] + "/api/fleet-state")
    assert fs["sessions"]["cfg-agent-fleet"]["persona"] == "persona:companion"
    assert [d["project"] for d in dots(fs, "persona:companion")] == ["life", "cfg-agent-fleet"] or \
        [d["project"] for d in dots(fs, "persona:companion")] == ["cfg-agent-fleet", "life"]
    write(trs[11], hook("Coordinator"), user("plan"), reply("**Coordinator** — planned."), user("ugh"), reply("**Companion** — breathe."),
          user("ok"), reply("**Coordinator** — on."))
    app._cache.clear()
    fs = _get(desk["base"] + "/api/fleet-state")
    assert fs["sessions"]["cfg-agent-fleet"]["persona"] == "persona:coordinator"


# CFG-1456 (the user 2026-12-12: "the coordinator / <its project's> chat shows <the coordinator persona's> icon in chat view, but the other projects show the project
# icon. thats wrong. it should be the persona in all session chats"): a session's chat view names, per reply, the persona that wrote
# it — the page draws her face beside it
def test_each_reply_of_a_sessions_chat_view_names_the_persona_that_wrote_it(desk):
    app, trs = desk["app"], desk["trs"]
    write(trs[21], hook("Coordinator"), user("hi"), reply("plain start"), user("I am tired"), reply("**Companion** — then rest a while."),
          user("and?"), reply("rest more"))
    app._cache.clear()
    v = _get(desk["base"] + "/api/session/life")
    got = [(m["text"][:11], m.get("persona")) for m in v["messages"] if m["role"] == "assistant"]
    print(got)
    assert got == [("plain start", "persona:coordinator"), ("**Companion", "persona:companion"), ("rest more", "persona:companion")], got
    write(trs[14], user("x"), reply("ok"))   # no hook persona, no name: the Coordinator, as the fleet state's dot has it
    app._cache.clear()
    v = _get(desk["base"] + "/api/session/waity")
    assert [(m["text"], m.get("persona")) for m in v["messages"] if m["role"] == "assistant"] == [("ok", "persona:coordinator")], v["messages"]


def test_the_gpu_queue_the_automatic_cls_and_a_failed_job_colour_a_session(desk, monkeypatch):
    app, tmp = desk["app"], desk["tmp"]
    # life waits in AFD's GPU queue (CFG-1284's lease data); hushed's automatic cls runs (CFG-1242); the Coordinator's job failed
    # (CFG-1270); waity keeps its question — a question outranks a restart (Q-1289-ONEDOT)
    monkeypatch.setattr(app, "lease_raw", lambda: {"capacity": 18420, "used": 18420, "free": 0, "unit": "MiB", "server_now": 1_796_341_200_000,
                                                   "active": [{"project": "alpha", "job": "talking-head", "amount": 18420, "granted_at": 1_796_340_000_000}],
                                                   "queue": [{"project": "life", "job": "voice", "amount": 8700, "position": 1}]})
    (tmp / ".afd-autocls.d").mkdir()
    (tmp / ".afd-autocls.d" / "31").write_text(f"state=running\nsid=s-sec\npct=85\nreason=\nat={int(time.time())}\nends=\nturn_at=\npostponed=0\nwoken_at={int(time.time())}\n")
    now = time.time()
    monkeypatch.setattr(app, "background", lambda *a: {"cfg-agent-fleet": {"agents": [], "jobs": [
        {"key": "job-1", "label": "Voice batch alpha", "state": "failed", "rc": 2, "started": now - 60, "ended": now - 10}]}})
    app._cache.clear()
    fs = _get(desk["base"] + "/api/fleet-state")
    s = fs["sessions"]
    assert {n: x["state"] for n, x in s.items()} == {"life": "gpu", "hushed": "restarting", "cfg-agent-fleet": "error", "waity": "question"}, s
    b = dots(fs, "persona:coordinator")
    assert [(d["project"], d["state"]) for d in b] == [("cfg-agent-fleet", "error"), ("waity", "question"), ("hushed", "restarting")], b
    assert "Voice batch alpha" in b[0]["why"] and "2" in b[0]["why"], b[0]
    assert dots(fs, "persona:companion")[0]["state"] == "gpu" and "queue" in dots(fs, "persona:companion")[0]["why"]


def test_a_failed_job_without_a_label_says_a_job_failed(desk, monkeypatch):
    """A job that has no label (a redacted one while the CFG-1339 screen switch is off, or a tmux job GPI never labelled)."""
    app = desk["app"]
    now = time.time()
    monkeypatch.setattr(app, "background", lambda *a: {"hushed": {"agents": [], "jobs": [
        {"key": "job-0", "label": None, "detail": None, "state": "failed", "rc": 1, "started": now - 60, "ended": now - 10}]}})
    app._cache.clear()
    fs = _get(desk["base"] + "/api/fleet-state")
    d = next(x for x in dots(fs, "persona:coordinator") if x["project"] == "hushed")
    assert d["state"] == "error" and d["why"] == "a job failed", d


# ---- CFG-1344: the project tile and the session tab show what the persona dot shows. The DEV saw the Coordinator's dot for
# a project in error ("Voice batch chat-d-001-<voice>-z8v exited 1") while that project's tile and tab said idle: "but then
# <the project> should have shown the error dot as well" ----
def test_a_projects_live_session_carries_its_persona_dots_state_and_why(desk, monkeypatch):
    app, base = desk["app"], desk["base"]
    now = time.time()
    monkeypatch.setattr(app, "background", lambda *a: {
        "cfg-agent-fleet": {"agents": [], "jobs": [{"key": "job-1", "label": "Voice batch chat-d-001-voice-z8v", "state": "failed",
                                                    "rc": 1, "started": now - 60, "ended": now - 10}]},
        "hushed": {"agents": [], "jobs": [{"key": "job-0", "label": None, "detail": None, "state": "failed", "rc": 1,
                                           "started": now - 60, "ended": now - 10}]}})
    app._cache.clear()
    # the desk first, before any fleet-state poll: its tiles still get the state
    live = {p["name"]: p["live"] for p in _get(base + "/api/state")["items"]["projects"]}
    fs = _get(base + "/api/fleet-state")
    assert set(live) == set(fs["sessions"]), live
    for name, s in fs["sessions"].items():
        assert (live[name]["state"], live[name]["why"]) == (s["state"], s["why"]), (name, live[name], s)
    c = live["cfg-agent-fleet"]
    assert c["state"] == "error" and c["why"] == "Voice batch chat-d-001-voice-z8v exited 1", c
    assert c["status"] == "idle" and c["context"] == 40, "the status word and the context stay the record's"
    assert live["hushed"]["state"] == "error" and live["hushed"]["why"] == "a job failed", "a job without a label"
    assert (live["waity"]["state"], live["life"]["state"]) == ("question", "working"), live
    assert live["waity"]["why"] is None and live["life"]["why"] is None
    # the session tab's own view of it (GET /api/session/<p>, the tab's dot when the desk does not list the project)
    v = _get(base + "/api/session/cfg-agent-fleet")["live"]
    assert (v["state"], v["why"]) == ("error", "Voice batch chat-d-001-voice-z8v exited 1") and v["status"] == "idle", v
    h = _get(base + "/api/session/hushed")
    assert h["confidential"] is False and (h["live"]["state"], h["live"]["why"]) == ("error", "a job failed"), h   # CFG-1339: a full tab
    # the job's 30 minutes are over: the tile, the tab and the dot go back to idle together
    monkeypatch.setattr(app, "background", lambda *a: {})
    app._cache.clear()
    live = {p["name"]: p["live"] for p in _get(base + "/api/state")["items"]["projects"]}
    assert (live["cfg-agent-fleet"]["state"], live["cfg-agent-fleet"]["why"]) == ("idle", None), live["cfg-agent-fleet"]
    assert _get(base + "/api/fleet-state")["sessions"]["cfg-agent-fleet"]["state"] == "idle"


def test_a_persona_on_her_own_brain_gets_a_dot_for_that_brain(desk):
    app = desk["app"]
    # everyone is on the fleet by default: no brain dot for anyone, only session dots
    fs = _get(desk["base"] + "/api/fleet-state")
    assert all(d["kind"] == "session" for p in fs["personas"].values() for d in p["dots"]), fs["personas"]
    assert dots(fs, "persona:coder") == []
    # the Z8 cannot be picked before its address is given (Q-1234-Z8: "not set up"); the dot for a member on an unset Z8 is
    # the owner's local Coordinator, tests/test_owner_pstate.py
    assert app.brains.set("coder", "z8") == (False, "Z8: not set up")
    # switched to LM Studio in its ▾: the model's state — not loaded here (a test never starts it): grey hollow, no note; the
    # Coordinator's own dots stay its sessions'
    assert app.brains.set("coder", "lmstudio") == (True, None)
    app._cache.clear()
    fs = _get(desk["base"] + "/api/fleet-state")
    assert dots(fs, "persona:coder") == [{"kind": "brain", "label": "LM Studio (this PC)", "state": "unloaded", "project": None, "since": None, "why": None}]
    assert dots(fs, "persona:coordinator") and all(d["kind"] == "session" and d["state"] != "off" for d in dots(fs, "persona:coordinator"))
    app.local._set("waiting", "waiting for the GPU — another job holds the card (queue #2)")
    app._cache.clear()
    d = dots(_get(desk["base"] + "/api/fleet-state"), "persona:coder")[0]
    assert d["state"] == "gpu" and "queue #2" in d["why"]
    # a cloud brain (Perplexity) has no probe: idle, named after the brain
    assert app.brains.set("coder", "perplexity") == (True, None)
    app._cache.clear()
    c = dots(_get(desk["base"] + "/api/fleet-state"), "persona:coder")
    assert c == [{"kind": "brain", "label": "Perplexity", "state": "idle", "project": None, "since": None, "why": None}], c


# ---- the AFOS logo (Q-1289-LOGO) and where the badge sits (Q-1289-WHERE, Q-1289-WEBTASK) ----
def test_the_logo_offers_built_in_marks_the_current_one_by_default_and_remembers_a_pick(desk):
    base, cfg = desk["base"], desk["cfg"]
    lg = _get(base + "/api/logo")
    # Q-1289-FACE (the DEV 2026-12-05, "Face as default logo"): the first choice and the default is the active persona's face —
    # it has no mark of its own (url None); the page shows that persona's portrait, so it follows the Coordinator → the Companion
    assert lg["active"] == "persona" and lg["place"] == "topleft" and lg["upload"] is None and lg["url"] is None, lg
    ids = [l["id"] for l in lg["logos"]]
    assert ids[0] == "persona" and lg["logos"][0]["url"] is None and "face" in lg["logos"][0]["label"].lower(), lg["logos"][0]
    marks = lg["logos"][1:]
    assert marks[0]["id"] == "afos" and len(marks) >= 5 and len(set(ids)) == len(ids) and all(l["url"] == f"/api/logo/{l['id']}.svg" and l["label"] for l in marks)
    for l in marks:
        with urllib.request.urlopen(base + l["url"], timeout=10) as r:
            body = r.read()
            assert r.headers["Content-Type"].startswith("image/svg+xml") and body.startswith(b"<svg") and b"<script" not in body, l
    assert [l["id"] for l in lg["logos"]] == [l["id"] for l in _get(base + "/api/logo")["logos"]]
    code, r = _post(base + "/api/logo", {"logo": ids[2]})
    assert (code, r["ok"]) == (200, True) and r["logo"]["active"] == ids[2] and r["logo"]["url"] == f"/api/logo/{ids[2]}.svg"
    assert _get(base + "/api/state")["logo"] == {"active": ids[2], "url": f"/api/logo/{ids[2]}.svg", "place": "topleft"}
    assert server.App(cfg).logo_view()["active"] == ids[2], "a restart reads it back from state/logo.json"
    for bad in ({"logo": "nope"}, {"logo": 3}, {"place": "ceiling"}, {}):
        code, r = _post(base + "/api/logo", bad)
        assert code == 400 and r["ok"] is False and r["error"], (bad, code, r)
    assert _get(base + "/api/logo")["active"] == ids[2]
    code, r = _post(base + "/api/logo", {"logo": "persona"})   # back to the face
    assert (code, r["ok"], r["logo"]["active"], r["logo"]["url"]) == (200, True, "persona", None), r


def test_the_badge_can_sit_top_left_or_in_the_taskbar(desk):
    base = desk["base"]
    for place in ("taskbar", "taskbar-beside", "topleft"):
        code, r = _post(base + "/api/logo", {"place": place})
        assert code == 200 and r["ok"] and r["logo"]["place"] == place, (place, r)
        assert _get(base + "/api/state")["logo"]["place"] == place
    assert [p["id"] for p in _get(base + "/api/logo")["places"]] == ["topleft", "taskbar", "taskbar-beside"]


PNG = b"\x89PNG\r\n\x1a\n" + b"\0" * 40
GIF = b"GIF89a" + b"\0" * 40
SVG = b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><circle cx="5" cy="5" r="4" fill="#f2b84b"/></svg>'


def test_an_uploaded_logo_is_kept_in_state_served_back_and_picked(desk):
    base, cfg = desk["base"], desk["cfg"]
    for data, ctype in ((PNG, "image/png"), (GIF, "image/gif"), (SVG, "image/svg+xml")):
        code, r = _post(base + "/api/logo/upload", None, ctype=ctype, raw=data, extra={"X-File-Name": "mine.bin"})
        assert code == 200 and r["ok"] and r["logo"]["active"] == "upload" and r["logo"]["upload"], (ctype, code, r)
        with urllib.request.urlopen(base + r["logo"]["upload"], timeout=10) as g:
            assert g.read() == data and g.headers["Content-Type"].startswith(ctype)
        assert r["logo"]["url"] == r["logo"]["upload"]
    files = sorted(p.name for p in (desk["tmp"] / "state").iterdir() if p.name.startswith("logo"))
    assert files == ["logo-upload.svg", "logo.json"], f"one upload at a time, in the shell's state dir: {files}"
    assert server.App(cfg).logo_view()["active"] == "upload"
    # back to a built-in mark: the upload stays offered ("your own") until replaced
    code, r = _post(base + "/api/logo", {"logo": "afos"})
    assert r["logo"]["active"] == "afos" and r["logo"]["upload"] == "/api/logo/upload"
    # refused: other types, an SVG with script, too large, a foreign origin
    for data, ctype, want in ((b"%PDF-1.4", "application/pdf", 415), (b"<svg><script>1</script></svg>", "image/svg+xml", 400),
                              (b"\xff\xd8\xff" + b"\0" * 9, "image/png", 400), (PNG + b"\0" * (2 * 1024 * 1024), "image/png", 413)):
        code, r = _post(base + "/api/logo/upload", None, ctype=ctype, raw=data)
        assert code == want and r["error"], (ctype, code, r)
    code, r = _post(base + "/api/logo/upload", None, ctype="image/png", raw=PNG, extra={"Origin": "http://evil.example"})
    assert code == 403
    assert _get(base + "/api/logo")["active"] == "afos"


# ---- CFG-1752: a record that says busy while Claude Code only waits for a Workflow — the state and the dot say idle ----
from aos import turn  # noqa: E402
from test_turn import LIB as TURN_LIB, MID_TOOL, WF_OPEN, write_rows  # noqa: E402


def test_a_session_waiting_only_for_a_workflow_has_an_idle_dot_a_mid_turn_one_a_working_dot(desk):
    """CFG-1752: life (pid 21) says busy. With its transcript's turn over but for the Workflow call AND the driver's probe seeing
    the workflow wait on its screen, its state and its dot are idle (as "shell", CFG-1736); with the probe saying busy, or mid-turn,
    they stay working — and mid-turn the probe is not even asked."""
    base, app, tmp = desk["base"], desk["app"], desk["tmp"]
    probe = tmp / "probe.sh"
    probe.write_text('#!/usr/bin/env bash\necho "$*" >> "$STUB/probes"\ncat "$STUB/probe.word"\n')
    probe.chmod(probe.stat().st_mode | stat.S_IEXEC)
    (tmp / "probe.word").write_text("workflow\n")
    app.turn_lib, app.turn_probe = turn.load_lib(str(TURN_LIB)), turn.TurnProbe(str(probe))
    write_rows(desk["trs"][21], WF_OPEN)
    fs = _get(base + "/api/fleet-state")
    assert fs["sessions"]["life"]["state"] == "idle", fs["sessions"]["life"]
    assert [(d["project"], d["state"]) for d in dots(fs, fs["sessions"]["life"]["persona"]) if d["project"] == "life"] == [("life", "idle")]
    typing_probes = lambda: [l for l in (tmp / "probes").read_text().splitlines() if not l.endswith(" --deny")]   # noqa: E731 — CFG-1768's light refusal read (`--probe --deny`) is a different read
    assert typing_probes() == ["21 --probe"]
    (tmp / "probe.word").write_text("busy\n")
    app._cache.pop("turn-21", None)
    fs = _get(base + "/api/fleet-state")
    assert fs["sessions"]["life"]["state"] == "working", "the transcript alone is not enough"
    write_rows(desk["trs"][21], MID_TOOL)
    (tmp / "probe.word").write_text("workflow\n")
    app._cache.pop("turn-21", None)
    fs = _get(base + "/api/fleet-state")
    assert fs["sessions"]["life"]["state"] == "working" and len(typing_probes()) == 2, "mid-turn: working, the screen not read for the typing decision"


WF_WAIT = {"kind": "workflow", "count": 1, "name": "nightly-sweep-1", "phase": 1, "phases": 2, "runtime": "55m50s", "tokens": "340.3k"}
WF_LABEL = "waiting on workflow nightly-sweep-1 · 1/2 · 55m50s"


def test_a_workflow_wait_carries_its_name_phase_and_runtime_to_the_state_the_dots_and_the_views(desk):
    """CFG-1756 (the user 2026-12-24 19:1x: "in the real console this is recognizable, in afos console mode it looks too similar to
    idling"): the probe's `wait <json>` travels as its own field — the fleet state's session, its persona dot, the session view's
    live (chat and console) — with the label the page shows; the status word stays "shell" and the state "idle"."""
    base, app, tmp = desk["base"], desk["app"], desk["tmp"]
    probe = tmp / "probe.sh"
    probe.write_text('#!/usr/bin/env bash\ncat "$STUB/probe.word"\n')
    probe.chmod(probe.stat().st_mode | stat.S_IEXEC)
    (tmp / "probe.word").write_text("wait " + json.dumps(WF_WAIT) + "\nworkflow\n")
    app.turn_lib, app.turn_probe = turn.load_lib(str(TURN_LIB)), turn.TurnProbe(str(probe))
    write_rows(desk["trs"][21], WF_OPEN)
    want = dict(WF_WAIT, label=WF_LABEL)
    s = _get(base + "/api/fleet-state")["sessions"]["life"]
    assert s["state"] == "idle" and s["wait"] == want and s["why"] == WF_LABEL, s
    fs = _get(base + "/api/fleet-state")
    assert [d.get("wait") for d in dots(fs, s["persona"]) if d["project"] == "life"] == ["workflow"], "the persona dot knows it too"
    for q in ("", "?view=console"):
        lv = _get(base + "/api/session/life" + q)["live"]
        assert lv["status"] == "shell" and lv["wait"] == want, (q, lv)
    # no longer waiting (mid-turn again): no wait anywhere, the state working
    write_rows(desk["trs"][21], MID_TOOL)
    app._cache.pop("turn-21", None)
    s = _get(base + "/api/fleet-state")["sessions"]["life"]
    assert s["state"] == "working" and s["wait"] is None and s["why"] is None, s
    assert _get(base + "/api/session/life")["live"].get("wait") is None
    # an idle session never has one
    assert _get(base + "/api/fleet-state")["sessions"]["cfg-agent-fleet"]["wait"] is None
