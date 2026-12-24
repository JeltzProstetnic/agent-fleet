"""Brains per persona in the shell (UN-102, CFG-1244), through the HTTP API.

The DEV's decisions: Q-1244-SHOW "Own tile only with own face" (a sub-persona on a local model gets a tile of its own; the
others switch the brain on their own tile), "every switch is made in the persona's ▾ menu and remembered; a switch mid-chat
hands the new brain the chat so far"; Q-1234-TOOLS (conversation with the persona's character plus the shell's own commands,
no fleet tools). Fakes only: no LM Studio, no AFD, no Azure, no live session, no Z8 (a stub answers like it: base …/v1,
Bearer key, reasoning_content beside content).

The `shell` fixture builds the server under the overlay in force (tests/conftest.py): the public team by default, an
installation's own team for a test marked `owner` — its personas.md sections and its work project follow the team's names
and the work family's word."""
import json
import stat
import threading
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

import server
from aos import brains, facets, lmstudio, overlay
from aos.model import ModelClient

STUB = """#!/usr/bin/env bash
case "$1" in
  list) printf 'cfg-agent-fleet: idle, pid 11, context 40 %%\\n' ;;
  read) echo "a reply" ;;
  send) printf '%s\\n' "$*" >> "$STUB_SENT"; exit 0 ;;
  *) exit 2 ;;
esac
"""
GIF = b"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9\x04\x00\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;"
STYLE, COMPANION_STYLE = "deadpan, dry as dust", "warm and unhurried"   # what their personas.md sections say
LOCAL_REPLY, Z8_REPLY, AZURE_REPLY = "Here, on a local model.", "Here, from the Z8.", "The coder, on Azure."


def personas_md():
    """foundation/personas.md with the Coordinator's and the Companion's sections under their default names — the team's
    under the overlay in force (personas.md is read under the default names, server brain_reply)."""
    n = {t["key"]: t["name"] for t in server.team_of(overlay.active())}
    return (f"## Persona\n\n### {n['coordinator']}\n- **Name**: {n['coordinator']}\n- **Style**: {STYLE}.\n\n"
            f"### {n['companion']}\n- **Name**: {n['companion']}\n- **Style**: {COMPANION_STYLE}.\n")


TRANSCRIPT = [
    {"type": "user", "message": {"content": "draft the toast for Sunday"}, "timestamp": "2026-12-03T20:00:00Z"},
    {"type": "assistant", "message": {"content": [{"type": "text", "text": "Here is a toast: to the long table."}]},
     "timestamp": "2026-12-03T20:00:05Z"},
]
SEED = [("user", "draft the toast for Sunday"), ("assistant", "Here is a toast: to the long table.")]   # the Coordinator tab's


class FakeLms:
    def __init__(self, loaded=False):
        self.calls, self.loaded = [], loaded

    def __call__(self, *args):
        self.calls.append(args)
        if args[0] == "ps":
            return 0, lmstudio.MODEL if self.loaded else "No models are currently loaded."
        if args[0] == "load":
            self.loaded = True
        return 0, "ok"


class FakeLease:
    def __init__(self, claim_rc=0, polls=()):
        self.calls, self.claim_rc, self.polls = [], claim_rc, list(polls)

    def claim(self):
        self.calls.append("claim")
        return self.claim_rc, {"id": "L1", "secret": "k", "term": 1, "ttl_s": 300,
                               "state": {0: "active", 10: "queued"}.get(self.claim_rc), "position": 1}

    def poll(self, lid):
        self.calls.append("poll")
        rc = self.polls.pop(0) if self.polls else 0
        return rc, {"state": "active" if rc == 0 else "queued", "term": 2, "position": 1}

    def renew(self, *a):
        return 0

    def release(self, *a):
        self.calls.append("release")
        return 0


class FakeModel:
    def __init__(self, reply="<think>a long plan about the user</think>" + LOCAL_REPLY):
        self.reply, self.seen = reply, []

    def chat(self, messages, max_tokens=None):
        self.seen.append(messages)
        return self.reply


class Z8Stub:
    """An endpoint like the Z8's (infrastructure 2026-12-05): base …/v1, `Authorization: Bearer <key>` or 401, the model's
    thinking in reasoning_content beside content. Nothing real is called."""

    def __init__(self, models=("qwen4-35b-a3b-uncensored",), key="k-test", reply=Z8_REPLY, port=0):
        self.models, self.key, self.reply, self.seen, self.bodies = list(models), key, reply, [], []
        stub = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def _send(self, code, obj):
                b = json.dumps(obj).encode()
                self.send_response(code)
                self.send_header("Content-Length", str(len(b)))
                self.end_headers()
                self.wfile.write(b)

            def _auth(self):
                stub.seen.append((self.command, self.path, self.headers.get("Authorization")))
                if self.headers.get("Authorization") != f"Bearer {stub.key}":
                    self._send(401, {"error": "unauthorized"})
                    return False
                return True

            def do_GET(self):
                if self._auth():
                    self._send(200, {"data": [{"id": m} for m in stub.models]})

            def do_POST(self):
                stub.bodies.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
                if self._auth():
                    self._send(200, {"choices": [{"message": {"content": stub.reply, "reasoning_content": "a long plan about the user"}}]})
        self.srv = ThreadingHTTPServer(("127.0.0.1", port), H)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.port = self.srv.server_address[1]
        self.base = f"http://127.0.0.1:{self.port}/v1"

    def stop(self):
        self.srv.shutdown()
        self.srv.server_close()


def _real_client(app):
    """The Z8 tests go through the real client (the key, the /v1 base, content only) — the fixture's FakeModel steps aside."""
    app.openai = lambda url, name, key=None: ModelClient(url, name, timeout=20, key=key)


@pytest.fixture
def shell(tmp_path, monkeypatch):
    script = tmp_path / "fs.sh"
    script.write_text(STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    sent = tmp_path / "sent.log"
    sent.write_text("")
    monkeypatch.setenv("STUB_SENT", str(sent))
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    work = facets.work_word()   # the work family's project: "work", or what the overlay in force calls it
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/cfg-agent-fleet` | x | w | code | active | n |\n"
        f"| {work} | P1 | — | `~/{work}` | x | w | corporate | active | n |\n"
        "| life | P1 | — | `~/life` | x | w | life | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (tmp_path / ".claude" / "foundation").mkdir(parents=True)
    (tmp_path / ".claude" / "foundation" / "personas.md").write_text(personas_md())
    gifs = tmp_path / "agif"
    gifs.mkdir()
    (gifs / "blink.gif").write_bytes(GIF)
    amap = tmp_path / "active-gifs.json"
    amap.write_text(json.dumps({"persona:coordinator-local": "blink.gif"}))   # a sub-persona's face, where a team has one
    tr = tmp_path / "coord.jsonl"
    tr.write_text("\n".join(json.dumps(e) for e in TRANSCRIPT) + "\n")
    allow = tmp_path / "allow.txt"
    allow.write_text(f"{brains.HERE}\n{tmp_path / 'cfg-agent-fleet'}\n{tmp_path / work}\n")
    monkeypatch.setenv("AZURE_AI_ALLOWLIST_FILE", str(allow))
    monkeypatch.setenv("AZURE_AI_API_KEY", "test-key-xyz")
    keyfile = tmp_path / ".config" / "z8-llm" / "api-key"   # the Z8's key, where the live shell reads it (cfg.home)
    keyfile.parent.mkdir(parents=True)
    keyfile.write_text("k-test\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script),
                        agif_map=str(amap), agif_dir=str(gifs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.transcript_for = lambda pid: str(tr)
    app.spawn = lambda f: f()
    lms, lease, model, az = FakeLms(), FakeLease(), FakeModel(), []
    app.local = lmstudio.LocalModel(lms=lms, lease=lease, probe=lambda: True, spawn=lambda f: f(), sleep=lambda s: None)
    app.openai = lambda url, name, key=None: model
    app.azure.caller = lambda endpoint, key, body: (az.append(body), {"content": [{"type": "text", "text": AZURE_REPLY}]})[1]
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{httpd.server_address[1]}"
    yield {"base": base, "app": app, "cfg": cfg, "sent": sent, "lms": lms, "lease": lease, "model": model, "azure": az,
           "allow": allow, "tmp": tmp_path, "keyfile": keyfile}
    httpd.shutdown()


def _get(url):
    try:
        with urllib.request.urlopen(url, timeout=20) as r:
            return r.status, r.headers.get("Content-Type"), r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.headers.get("Content-Type"), e.read()


def _json(url):
    code, _, body = _get(url)
    return code, json.loads(body)


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def _state(s):
    return _json(s["base"] + "/api/state")[1]


def _team(s):
    return {t["id"]: t for t in _state(s)["items"]["team"]}


def test_every_persona_carries_its_brain_and_its_menu(shell):
    st = _state(shell)
    team = {t["id"]: t for t in st["items"]["team"]}
    menus = st["brains"]["menus"]
    # the five roles, all on the fleet by default, none ever off
    assert {k: team["persona:" + k]["brain"] for k in ("coordinator", "companion", "designer", "coder", "legal")} == {
        "coordinator": "fleet", "companion": "fleet", "designer": "fleet", "coder": "fleet", "legal": "fleet"}
    assert all("off" not in t for t in team.values())
    # every persona: the fleet, LM Studio, the Z8 and Perplexity (CFG-1300), then her own coming switch
    assert [o["id"] for o in menus["coder"]] == ["fleet", "lmstudio", "z8", "perplexity", "cheap-coder"], menus["coder"]
    assert [o["id"] for o in menus["designer"]] == ["fleet", "lmstudio", "z8", "perplexity", "writer"], menus["designer"]
    # a brain of its own (not the fleet): every persona has its own tab (UN-117), on the fleet a lightweight Claude
    assert not any(t["own_brain"] for t in team.values()), team
    assert _post(shell["base"] + "/api/persona-brain", {"persona": "coder", "brain": "lmstudio"})[0] == 200
    assert _team(shell)["persona:coder"]["own_brain"] and not _team(shell)["persona:companion"]["own_brain"]
    code, r = _post(shell["base"] + "/api/desktops/fork", {"preset": "work"})
    st = _state(shell)
    legal = {t["id"]: t for t in st["items"]["team"]}["persona:legal"]
    assert code == 200 and legal["brain"] == "fleet" and not legal["own_brain"], legal
    # Perplexity is in every menu on every desktop (an installation may keep it to its work desktops)
    assert [o["id"] for o in st["brains"]["menus"]["legal"]] == ["fleet", "lmstudio", "z8", "perplexity"]


def test_a_brain_switch_is_kept_across_a_restart(shell):
    code, r = _post(shell["base"] + "/api/persona-brain", {"persona": "companion", "brain": "lmstudio"})
    assert code == 200 and r["ok"] and r["tab"] == "persona:companion", r
    again = server.App(shell["cfg"]).build_state()
    assert {t["id"]: t for t in again["items"]["team"]}["persona:companion"]["brain"] == "lmstudio"


@pytest.mark.parametrize("body", [{"persona": "coder", "brain": "cheap-coder"}, {"persona": "companion", "brain": "z8"},
                                  {"persona": "nobody", "brain": "fleet"}, {"persona": "companion"}, {}])
def test_a_coming_unset_or_unknown_brain_is_refused(shell, body):
    code, r = _post(shell["base"] + "/api/persona-brain", body)
    assert code == 400 and r["ok"] is False and r["error"], (code, r)
    assert _team(shell)["persona:coder"]["brain"] == shell["app"].brains.defaults["coder"], "a refused switch changes nothing"


def test_the_z8_address_makes_it_selectable(shell):
    assert _post(shell["base"] + "/api/brain-url", {"brain": "z8", "url": "nope"})[0] == 400
    code, r = _post(shell["base"] + "/api/brain-url", {"brain": "z8", "url": "http://10.0.0.77:1234"})
    z8 = {o["id"]: o for o in _state(shell)["brains"]["menus"]["companion"]}["z8"]
    assert code == 200 and not z8["disabled"] and z8["url"] == "http://10.0.0.77:1234", z8
    assert _post(shell["base"] + "/api/persona-brain", {"persona": "companion", "brain": "z8"})[0] == 200


def test_on_lm_studio_a_persona_loads_gemma_and_answers_in_her_own_tab(shell):
    """Switched to LM Studio, a line in her tab takes the GPU lease, loads Gemma and answers with her character, the
    reasoning never shown and nothing typed into the Coordinator session (Q-1234-START, Q-1234-TOOLS)."""
    code, r = _post(shell["base"] + "/api/persona-brain", {"persona": "companion", "brain": "lmstudio"})
    assert code == 200 and r["ok"], r
    code, r = _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "how is the day"})
    code2, v = _json(shell["base"] + "/api/persona-chat/companion")
    sysmsg = shell["model"].seen[0][0]
    assert code == 200 and r["pending"] is True, r
    assert shell["sent"].read_text() == "", "the Coordinator session got the line"
    assert code2 == 200 and [(m["role"], m["text"]) for m in v["messages"] if m["role"] != "note"] == [
        *SEED, ("user", "how is the day"), ("assistant", LOCAL_REPLY)], v["messages"]   # the Coordinator chat so far, then hers
    assert "a long plan" not in json.dumps(v), "reasoning text reached the chat"
    assert sysmsg["role"] == "system" and COMPANION_STYLE in sysmsg["content"] and "no fleet tools" in sysmsg["content"]
    assert any(c[0] == "load" for c in shell["lms"].calls) and shell["lease"].calls[0] == "claim"
    assert v["brain"]["id"] == "lmstudio" and v["status"]["state"] == "ready"


def test_the_coordinator_on_the_fleet_still_gets_the_line(shell):
    from test_mailbox_server import outbox_texts
    code, r = _post(shell["base"] + "/api/chat", {"text": "how is the day"})
    assert code == 200 and r.get("why") == "queued" and "tab" not in r, r
    assert outbox_texts(shell["tmp"], "coord") == ["how is the day"] and shell["sent"].read_text() == "", "the line is mail in the Coordinator's outbox, nothing typed (CFG-1705)"


# ---- the Z8: an OpenAI-compatible model server on the LAN (CFG-1297, aos/endpoint.py) ----
def _dots(s, pid):
    s["app"]._cache.clear()
    return _json(s["base"] + "/api/fleet-state")[1]["personas"][pid]["dots"]


def test_on_the_z8_a_persona_answers_with_the_key_and_without_the_models_thinking(shell):
    """Its address given in the ▾, the Z8 is any persona's brain: its key read at request time and never shown in any answer
    of the API, its thinking (reasoning_content) never in the chat, its dot the Z8's."""
    stub = Z8Stub()
    _real_client(shell["app"])
    try:
        assert _post(shell["base"] + "/api/brain-url", {"brain": "z8", "url": stub.base})[0] == 200
        assert _post(shell["base"] + "/api/persona-brain", {"persona": "companion", "brain": "z8"})[0] == 200
        v = _json(shell["base"] + "/api/persona-chat/companion")[1]
        assert v["status"] == {"state": "ready", "detail": "", "model": "qwen4-35b-a3b-uncensored"}, v["status"]
        code, r = _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "how is the day"})
        v = _json(shell["base"] + "/api/persona-chat/companion")[1]
        fs = _json(shell["base"] + "/api/fleet-state")[1]
        dots = _dots(shell, "persona:companion")
    finally:
        stub.stop()
    talk = [(m["role"], m["text"]) for m in v["messages"] if m["role"] != "note"]
    assert code == 200 and talk == [*SEED, ("user", "how is the day"), ("assistant", Z8_REPLY)], v["messages"]
    assert "a long plan" not in json.dumps(v), "reasoning_content reached the chat"
    body = stub.bodies[0]
    assert body["model"] == "qwen4-35b-a3b-uncensored" and body["messages"][0]["role"] == "system"
    assert COMPANION_STYLE in body["messages"][0]["content"] and body["messages"][-1]["content"] == "how is the day"
    assert stub.seen and all(a == "Bearer k-test" for _, _, a in stub.seen) and {p for _, p, _ in stub.seen} == {"/v1/models", "/v1/chat/completions"}, stub.seen
    assert shell["model"].seen == [] and shell["lms"].calls == []
    assert dots == [{"kind": "brain", "label": "Z8", "state": "idle", "project": None, "since": None, "why": None}], dots
    for blob in (v, fs, _state(shell)):   # the key is read at request time and never shown: not in any answer of the API
        assert "k-test" not in json.dumps(blob)
    assert "k-test" not in json.dumps(shell["app"].chats.log("companion"))


def test_a_layout_sentence_in_a_personas_own_chat_is_a_line_for_her_never_a_command(shell):
    # CFG-1367 (the DEV 2026-12-08, option (a)): AFOS never takes a chat line as a layout or filter command itself — her own chats too
    before = _json(shell["base"] + "/api/state")[1]["areas"]
    code, r = _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "people bigger"})
    assert code == 200 and r == {"ok": True, "pending": True}, r
    assert _json(shell["base"] + "/api/state")[1]["areas"] == before
    assert any(e.get("role") == "user" and e.get("text") == "people bigger" for e in shell["app"].chats.log("companion"))


def test_a_persona_on_lm_studio_says_it_waits_for_the_gpu_and_then_answers(shell):
    seen = []
    app = shell["app"]
    assert _post(shell["base"] + "/api/persona-brain", {"persona": "companion", "brain": "lmstudio"})[0] == 200
    lease = FakeLease(claim_rc=10, polls=[10, 0])
    app.local = lmstudio.LocalModel(lms=shell["lms"], lease=lease, probe=lambda: True, spawn=lambda f: f(),
                                    sleep=lambda s: seen.append(_json(shell["base"] + "/api/persona-chat/companion")[1]))
    later = []
    app.spawn = later.append   # the reply waits until the card is ours
    code, r = _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "hello"})
    for f in later:
        f()
    v = _json(shell["base"] + "/api/persona-chat/companion")[1]
    assert code == 200 and r["pending"] is True, r
    assert seen and seen[0]["status"]["state"] == "waiting" and "waiting for the GPU" in seen[0]["status"]["detail"], seen
    assert seen[0]["pending"] is True
    assert v["pending"] is False and v["messages"][-1]["text"] == LOCAL_REPLY, v


def test_a_switch_mid_chat_hands_the_new_brain_the_coordinator_chat_so_far(shell):
    code, r = _post(shell["base"] + "/api/persona-brain", {"persona": "companion", "brain": "lmstudio"})
    v = _json(shell["base"] + "/api/persona-chat/companion")[1]
    _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "shorter please"})
    msgs = shell["model"].seen[-1]
    assert code == 200 and r["tab"] == "persona:companion", r
    assert [m["text"] for m in v["messages"] if m["role"] != "note"] == ["draft the toast for Sunday", "Here is a toast: to the long table."]
    assert [m["role"] for m in msgs] == ["system", "user", "assistant", "user"], msgs
    assert msgs[1]["content"] == "draft the toast for Sunday" and msgs[-1]["content"] == "shorter please"


def test_switching_to_the_fleet_keeps_the_chat_in_the_personas_history_and_types_nothing(shell):
    """Q-1244-B2 (the DEV 2026-12-03): "project session logs go to the projects as files with handover type, persona sessions
    go to the persona session history" — a switch to the fleet never types into the Coordinator session. UN-117 (CFG-1267):
    her own tab goes on, on the fleet's Claude without tools, with her chat so far."""
    assert _post(shell["base"] + "/api/persona-brain", {"persona": "coder", "brain": "lmstudio"})[0] == 200
    _post(shell["base"] + "/api/persona-chat/coder/send", {"text": "write the parser"})
    code, r = _post(shell["base"] + "/api/persona-brain", {"persona": "coder", "brain": "fleet"})
    log = shell["app"].chats.log("coder")
    print("switch:", r, "| typed into the fleet:", repr(shell["sent"].read_text()), "| history:", [e["role"] for e in log])
    assert code == 200 and r["tab"] == "persona:coder" and r["handed"] is True and "nothing was typed" in r["why"], r
    assert shell["sent"].read_text() == ""
    assert any(e["text"] == "write the parser" for e in log) and "Claude" in log[-1]["text"], log
    seen = []
    shell["app"].claude = brains.ClaudeBrain(str(shell["tmp"] / "cc"), str(shell["tmp"]), runner=lambda argv, stdin, env, cwd, timeout: (
        seen.append(stdin), (0, '{"type":"result","is_error":false,"result":"On Claude now."}\n', ""))[1])
    code, r = _post(shell["base"] + "/api/persona-chat/coder/send", {"text": "more"})
    assert code == 200 and r["pending"] is True, r
    assert seen and "write the parser" in seen[0] and LOCAL_REPLY in seen[0], seen
    assert shell["app"].chats.log("coder")[-1]["text"] == "On Claude now." and shell["sent"].read_text() == ""


def test_a_persona_chat_for_nobody_is_not_found(shell):
    assert _get(shell["base"] + "/api/persona-chat/nobody")[0] == 404
    assert _post(shell["base"] + "/api/persona-chat/nobody/send", {"text": "x"})[0] == 404
    assert _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "x"})[0] == 200   # on the fleet: her own chat (UN-117)


def test_the_badge_poll_keeps_its_shape(shell):
    _post(shell["base"] + "/api/persona", {"id": "persona:companion"})
    code, p = _json(shell["base"] + "/api/persona")
    assert code == 200 and p == {"active": "persona:companion", "working": False}, p
