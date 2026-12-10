"""Every persona's brain is settable and switchable (UN-102, CFG-1244): the options per persona, the defaults (everyone on
the fleet), the remembered choice, the Z8 "not set up" until the user gives its address (Q-1234-Z8), the private-context
check behind the Azure warning (Q-SANJAY-AZURE) and the OpenAI-compatible client. No real model call: the HTTP calls are
local fakes."""
import json

import pytest

from aos import brains, facets

BASE = ["fleet", "lmstudio", "z8", "perplexity"]


def _store(tmp_path, raw=None):
    path = tmp_path / "persona-brains.json"
    if raw is not None:
        path.write_text(raw)
    return brains.Store(str(path))


def test_defaults_everyone_on_the_fleet(tmp_path):
    s = _store(tmp_path)
    assert {k: s.active(k) for k in ("coordinator", "companion", "designer", "coder", "legal")} == {
        "coordinator": "fleet", "companion": "fleet", "designer": "fleet", "coder": "fleet", "legal": "fleet"}
    assert s.defaults == {k: "fleet" for k in brains.PERSONA_OPTIONS} and s.fallback == {} and s.locals == ("coordinator",)
    z8 = {o["id"]: o for o in s.menu("companion")}["z8"]
    assert not z8["on"] and z8["disabled"] and z8["why"] == "not set up", z8
    assert s.option("companion") == {"kind": "fleet", "label": "Agent fleet (Claude Code)", "id": "fleet"} and s.url("z8") is None


def test_every_persona_offers_fleet_lm_studio_z8_and_perplexity_plus_its_coming_switch(tmp_path):
    s = _store(tmp_path)
    ids = {k: [o["id"] for o in s.menu(k)] for k in ("coordinator", "companion", "designer", "coder", "legal")}
    assert ids == {"coordinator": BASE, "companion": BASE, "legal": BASE, "designer": BASE + ["writer"],
                   "coder": BASE + ["cheap-coder"]}, ids
    assert set(s.options) == set(brains.PERSONA_OPTIONS) and "azure" not in s.all_options, "no overlay: no Azure"
    coder = {o["id"]: o for o in s.menu("coder")}
    assert coder["fleet"]["on"] and not coder["lmstudio"]["on"], coder
    assert coder["cheap-coder"]["disabled"] and "coming" in coder["cheap-coder"]["why"], coder["cheap-coder"]
    assert {o["id"]: o for o in s.menu("designer")}["writer"]["disabled"]
    lm = coder["lmstudio"]
    assert lm["label"] == "LM Studio (this PC)" and lm["model"] == "gemma-4-31b-it-abliterated" and lm["url"] == "http://127.0.0.1:1234"


@pytest.mark.parametrize("raw", ["{broken", "[1, 2]", json.dumps({"brains": {"coder": "nonsense", "companion": 5}, "an_old_key": "companion"}),
                                 json.dumps({"brains": [], "urls": {"z8": 7}})])
def test_a_broken_or_odd_file_falls_back_to_the_defaults(tmp_path, raw):
    s = _store(tmp_path, raw)
    assert s.active("coder") == "fleet" and s.active("companion") == "fleet"
    assert {o["id"]: o for o in s.menu("companion")}["z8"]["disabled"]


def test_a_switch_is_remembered(tmp_path):
    s = _store(tmp_path)
    assert s.set("companion", "lmstudio") == (True, None)
    assert brains.Store(s.path).active("companion") == "lmstudio"


@pytest.mark.parametrize("key,bid,why", [("coder", "cheap-coder", "coming"), ("designer", "writer", "coming"),
                                         ("companion", "z8", "not set up"), ("coder", "azure", "not an option"),
                                         ("nobody", "fleet", "unknown persona"), ("companion", "gpt", "not an option")])
def test_coming_unset_and_unknown_choices_are_refused(tmp_path, key, bid, why):
    s = _store(tmp_path)
    ok, msg = s.set(key, bid)
    assert not ok and why in msg, msg
    assert s.active("coder") == "fleet" and s.active("companion") == "fleet"


def test_z8_is_not_set_up_until_its_address_is_given_then_selectable(tmp_path):
    """Q-1234-Z8: "'Not set up' for now" — the item shows "not set up" with a URL field."""
    s = _store(tmp_path)
    before = {o["id"]: o for o in s.menu("companion")}["z8"]
    assert before["disabled"] and before["why"] == "not set up" and before["url"] is None, before
    assert s.set_url("z8", "http://10.0.0.77:1234/") is True
    after = {o["id"]: o for o in brains.Store(s.path).menu("companion")}["z8"]
    assert not after["disabled"] and after["url"] == "http://10.0.0.77:1234", after
    assert s.set("companion", "z8") == (True, None) and s.url("z8") == "http://10.0.0.77:1234"
    assert s.option("companion")["url"] == "http://10.0.0.77:1234"
    assert s.set_url("z8", "") is True and s.active("companion") == "fleet"   # cleared: back to the default
    assert s.url("z8") is None


@pytest.mark.parametrize("url", ["ftp://z8:21", "javascript:alert(1)", "http://user:pw@z8:1234", "http://" + "x" * 300,
                                 "z8:1234", 7, None])
def test_a_bad_z8_address_is_refused(tmp_path, url):
    s = _store(tmp_path)
    assert s.set_url("z8", url) is False and s.set_url("lmstudio", "http://x:1") is False
    assert {o["id"]: o for o in s.menu("companion")}["z8"]["disabled"]


def test_an_older_files_unknown_key_is_read_without_error_and_forgotten(tmp_path):
    """A file written by an older shell still loads; a key the store no longer knows goes with the next save."""
    s = _store(tmp_path, json.dumps({"brains": {"companion": "lmstudio"}, "an_old_key": "companion"}))
    assert s.active("companion") == "lmstudio" and s.active("coordinator") == "fleet"
    assert s.set("companion", "fleet") == (True, None)
    assert "an_old_key" not in json.loads(open(s.path).read())


PERSONAS_MD = """# Default Personas

## Persona

### Coordinator
- **Name**: Coordinator
- **Traits**: efficient, dry-humor, no-small-talk
- **Style**: Base Opus with minimal flavoring. Humor is labeled sarcasm — deadpan, dark, dry as dust.

### Companion
- **Name**: Companion
- **Traits**: warm
"""


def test_the_coordinator_section_of_personas_md_is_his_system_prompt():
    sec = brains.persona_section(PERSONAS_MD, "Coordinator")
    assert "dry as dust" in sec and "efficient, dry-humor" in sec and "warm" not in sec and "Companion" not in sec, sec
    prompt = brains.system_prompt({"name": "Coordinator", "role": "Local model", "line": "Here."}, sec)
    assert "dry as dust" in prompt and "no fleet tools" in prompt and "people bigger" in prompt, prompt
    assert brains.persona_section(PERSONAS_MD, "Hans") == ""
    plain = brains.system_prompt({"name": "Hans", "role": "Code and automation", "line": "I build and fix the tools."}, "")
    assert "Hans" in plain and "Code and automation" in plain and "I build and fix the tools." in plain


@pytest.mark.parametrize("raw,want", [("<think>plan the answer</think>\nHello", "Hello"),
                                      ("<thinking>x</thinking>Hi there", "Hi there"),
                                      ("<think>cut off before the answer", ""), (None, ""), ("  plain  ", "plain")])
def test_reasoning_never_reaches_the_chat(raw, want):
    """The DEV: text intelligence first, so Gemma reasons — but its reasoning is never shown."""
    assert brains.clean_reply(raw) == want


def test_the_chat_so_far_becomes_alternating_messages_starting_with_the_user():
    log = [{"role": "assistant", "text": "earlier"}, {"role": "note", "text": "now on LM Studio"},
           {"role": "user", "text": "a"}, {"role": "user", "text": "b"}, {"role": "assistant", "text": "c"},
           {"role": "note", "text": "x"}, {"role": "assistant", "text": "d"}, {"role": "user", "text": "e"}]
    assert brains.chat_messages(log, 10_000) == [{"role": "user", "content": "a\n\nb"},
                                                 {"role": "assistant", "content": "c\n\nd"}, {"role": "user", "content": "e"}]
    short = brains.chat_messages(log, 6)   # the newest that fit, still starting with the user
    assert short == [{"role": "user", "content": "e"}], short


def _known():
    projects = [{"name": "work", "parent": "", "type": "corporate"}, {"name": "pdp", "parent": "work", "type": "code"},
                {"name": "lab", "parent": "", "type": "research"}, {"name": "life", "parent": "", "type": "life"}]
    return facets.known(projects, ["Work", "Personal"])


def test_a_desktop_without_work_projects_is_a_private_context():
    k = _known()
    assert brains.private_desk(facets.preset(k, "private"), k) is True
    assert brains.private_desk(facets.preset(k, "research"), k) is True
    assert brains.private_desk(facets.empty(), k) is False   # Mixed
    assert brains.private_desk(facets.preset(k, "work"), k) is False


def test_the_azure_warning_names_the_persona_the_reason_and_the_way_out():
    """Q-SANJAY-AZURE ("afos warns if azure context in private"): a warning only, for a persona an installation puts on its
    work's Azure AI; none outside a private context."""
    assert brains.azure_warning("Hans", False, "cfg-agent-fleet", True) is None
    w = brains.azure_warning("Hans", True, "cfg-agent-fleet", True)
    assert "Hans is on your work's Azure AI" in w and "private things only" in w and "switch Hans's brain" in w, w
    w = brains.azure_warning("Hans", False, "notes", False)
    assert "notes is not on the Azure allowlist" in w, w


def test_the_openai_client_lists_models_and_leaves_room_for_reasoning():
    """The Z8 is addressed by URL only (Q-1234-Z8), so its model is the first one it serves; a reasoning model gets a
    token budget for the thought and the answer."""
    import threading
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from aos.model import ModelClient
    bodies = []

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def _send(self, obj):
            b = json.dumps(obj).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)

        def do_GET(self):
            self._send({"data": [{"id": "qwen-72b"}, {"id": "gemma"}]})

        def do_POST(self):
            bodies.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
            self._send({"choices": [{"message": {"content": None, "reasoning_content": "thinking"}}]})
    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        c = ModelClient(f"http://127.0.0.1:{srv.server_address[1]}", "qwen-72b")
        models, reply = c.models(), c.chat([{"role": "user", "content": "hi"}], max_tokens=4096)
    finally:
        srv.shutdown()
    assert models == ["qwen-72b", "gemma"] and reply == "" and bodies[0]["max_tokens"] == 4096, (models, reply, bodies)
    assert "reasoning_effort" not in bodies[0]   # the DEV: text intelligence first — reasoning stays on
    assert ModelClient("http://127.0.0.1:9", "m", timeout=0.3).models() == []


def test_the_openai_client_takes_a_v1_base_and_sends_the_bearer_key():
    """The Z8 (infrastructure 2026-12-05, CFG-1297): base http://10.0.0.207:8080/v1, `Authorization: Bearer <key>`, the
    thinking in reasoning_content beside content. The client strips a trailing /v1 so both forms of the address reach
    /v1/models, sends the key on every request, shows content only — and list_models() lets a 401 through to the caller
    (models() stays the quiet form: [] when anything is wrong)."""
    import threading
    import urllib.error
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from aos.model import ModelClient
    seen = []

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def _send(self, code, obj):
            b = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)

        def _ok(self):
            seen.append((self.command, self.path, self.headers.get("Authorization")))
            if self.headers.get("Authorization") != "Bearer k-1":
                self._send(401, {"error": "unauthorized"})
                return False
            return True

        def do_GET(self):
            if self._ok():
                self._send(200, {"data": [{"id": "qwen4-35b-a3b-uncensored"}]})

        def do_POST(self):
            self.rfile.read(int(self.headers["Content-Length"]))
            if self._ok():
                self._send(200, {"choices": [{"message": {"content": "Here.", "reasoning_content": "a long plan"}}]})
    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{srv.server_address[1]}"
    try:
        c = ModelClient(base + "/v1", "qwen4-35b-a3b-uncensored", key="k-1")
        assert c.base_url == base
        assert c.list_models() == ["qwen4-35b-a3b-uncensored"] and c.models() == ["qwen4-35b-a3b-uncensored"]
        assert c.chat([{"role": "user", "content": "hi"}]) == "Here."
        bad = ModelClient(base + "/v1/", "m", key="wrong")
        assert bad.models() == []
        with pytest.raises(urllib.error.HTTPError) as e:
            bad.list_models()
        assert e.value.code == 401
        assert ModelClient(base, "m").models() == [], "no key: refused, quietly"
    finally:
        srv.shutdown()
    assert [(m, p) for m, p, _ in seen[:3]] == [("GET", "/v1/models"), ("GET", "/v1/models"), ("POST", "/v1/chat/completions")], seen
    assert all(a == "Bearer k-1" for _, _, a in seen[:3]) and seen[3][2] == "Bearer wrong" and seen[-1][2] is None, seen
