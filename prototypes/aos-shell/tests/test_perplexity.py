"""The Perplexity brain (CFG-1300, the DEV: "I also want a perplexity option for all personas … via the perplexity api"):
every persona of the team, on every desktop (an installation's overlay may keep it to its work desktops). Three models,
sonar-reasoning-pro first (Q-PPLX-MODEL, the DEV: "4. and the default is reasoning-pro"), switched per persona in her ▾ and
remembered. The [1] markers stay in the text; the sources are a numbered list under the answer, stored on the chat entry
(Q-PPLX-SOURCES). The key is read from ~/.config/perplexity/api-key per request, never logged, never sent to the page.
Data limit (Q-1300-PII): no project names, nothing beyond her system prompt and her own chat (plus the files attached there)
— the Coordinator's transcript is never seeded into a chat that goes to Perplexity.
No real Perplexity call: a local fake answers like api.perplexity.ai; the key is a test string."""
import base64
import json
import os
import threading
from dataclasses import replace
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

import server
from aos import brains
from test_attachments import PNG, _upload
from test_persona_brains import _dots, _get, _json, _post, _state, _team, shell  # noqa: F401
from test_persona_ownchat import FakeClaude

MODELS = ["sonar-reasoning-pro", "sonar-pro", "sonar"]
NOT_SET_UP = "Perplexity is not set up (no API key on this machine)"
WIKI = {"n": 1, "title": "Wikipedia", "url": "https://en.wikipedia.org/wiki/Zirconia", "site": "en.wikipedia.org"}
MDN = {"n": 3, "title": "MDN", "url": "https://developer.mozilla.org/x", "site": "developer.mozilla.org"}


# ---- the Store: the options, every desktop, the remembered model ----
def _store(tmp_path, work=None):
    path = str(tmp_path / "persona-brains.json")
    return brains.Store(path, work=work) if work is not None else brains.Store(path)


def test_perplexity_is_a_real_option_with_three_models_reasoning_pro_first():
    """Q-PPLX-MODEL; main's "coming (CFG-1300)" placeholder is gone — a second "perplexity" key in OPTIONS would win silently."""
    assert brains.OPTIONS["perplexity"] == {"kind": "perplexity", "label": "Perplexity", "models": MODELS,
                                            "default_model": "sonar-reasoning-pro"}
    assert brains.PPLX_MODELS == MODELS and brains.PPLX_DEFAULT_MODEL == "sonar-reasoning-pro"
    with open(os.path.join(brains.HERE, "aos", "brains.py"), encoding="utf-8") as fh:
        src = fh.read()
    assert src.count('    "perplexity": {') == 1, "one OPTIONS entry for perplexity"
    assert "coming (CFG-1300)" not in src


def test_every_persona_offers_perplexity():
    """The DEV: "for all personas" — the five roles each have it after their base brains, before their own coming switch."""
    opts = brains.PERSONA_OPTIONS
    assert opts["coordinator"] == opts["companion"] == opts["legal"] == brains.BASE + ("perplexity",)
    assert opts["designer"] == brains.BASE + ("perplexity", "writer") and opts["coder"] == brains.BASE + ("perplexity", "cheap-coder")
    assert set(opts) == {"coordinator", "companion", "legal", "designer", "coder"}


def test_perplexity_is_in_every_menu_on_every_desktop_and_selectable(tmp_path):
    """One callable given at construction, Store(path, work=…), says whether the desktop is work-only; without an overlay that
    keeps Perplexity to work desktops it never hides or refuses it."""
    desk = [False]
    s = _store(tmp_path, work=lambda: desk[0])
    assert not s.pplx_work_only and s.pplx_everywhere == set()
    for w in (False, True):
        desk[0] = w
        p = {o["id"]: o for o in s.menu("companion")}["perplexity"]
        assert (p["on"], p["disabled"], p["why"], p["models"], p["active_model"]) == (False, False, None, MODELS, "sonar-reasoning-pro"), (w, p)
    desk[0] = False
    assert s.set("companion", "perplexity") == (True, None) and s.active("companion") == "perplexity"
    assert s.option("companion") == dict(brains.OPTIONS["perplexity"], id="perplexity", model="sonar-reasoning-pro")
    assert {o["id"]: o["on"] for o in s.menu("companion")}["perplexity"] is True
    plain = brains.Store(str(tmp_path / "persona-brains.json"))   # no callable (an old caller): the same
    assert plain.active("companion") == "perplexity"


def test_the_model_is_remembered_per_persona_and_junk_is_refused(tmp_path):
    """Q-PPLX-MODEL: switched in her ▾, remembered. An unknown model or an unknown persona is refused (nothing is written for
    them); a persona not on Perplexity yet keeps the pick for when she switches."""
    s = _store(tmp_path)
    s.set("companion", "perplexity")
    assert s.set_pplx_model("companion", "sonar-pro") == (True, None) and s.option("companion")["model"] == "sonar-pro"
    assert {o["id"]: o for o in s.menu("companion")}["perplexity"]["active_model"] == "sonar-pro"
    ok, why = s.set_pplx_model("companion", "gpt-4")
    assert not ok and "gpt-4" in why
    assert s.set_pplx_model("nobody", "sonar") == (False, "unknown persona")
    assert s.set_pplx_model("coordinator", "sonar") == (True, None)   # on the fleet today: remembered for the switch
    assert s.option("coordinator")["id"] == "fleet" and "model" not in s.option("coordinator")
    s.set("coordinator", "perplexity")
    assert s.option("coordinator")["model"] == "sonar" and s.option("companion")["model"] == "sonar-pro"


def test_a_file_with_junk_models_keeps_only_the_known_ones(tmp_path):
    path = tmp_path / "persona-brains.json"
    path.write_text(json.dumps({"brains": {"companion": "perplexity", "coder": "perplexity"},
                                "pplx_models": {"companion": "gpt-4", "coder": "sonar", "nobody": "sonar", "coordinator": 7}}))
    s = brains.Store(str(path))
    assert s.option("companion")["model"] == "sonar-reasoning-pro" and s.option("coder")["model"] == "sonar"
    s.set_pplx_model("companion", "sonar-pro")
    assert json.loads(path.read_text())["pplx_models"] == {"coder": "sonar", "companion": "sonar-pro"}


# ---- the sources (Q-PPLX-SOURCES) ----
def test_sources_come_from_search_results_else_citations_only_as_http_links_numbered_as_cited():
    """Title and site from search_results, the hostname as title from citations; only a str http(s) URL becomes a link (a
    javascript: or data: one, a number, a missing url are dropped); a dropped one keeps the others' numbers — they are the
    [n] markers in the text."""
    sr = [{"title": "Wikipedia", "url": "https://en.wikipedia.org/wiki/Zirconia"}, {"title": "x", "url": "javascript:alert(1)"},
          {"title": "MDN", "url": "https://developer.mozilla.org/x"}, {"title": "y", "url": "data:text/html,hi"},
          {"title": "z", "url": 7}, {"title": "w"}, "junk", {"title": "", "url": "ftp://x.org/f"}, {"url": "https://x.org/"}]
    assert brains.parse_pplx_sources({"search_results": sr}) == [WIKI, MDN, {"n": 9, "title": "x.org", "url": "https://x.org/", "site": "x.org"}]
    cit = ["https://example.com/page1", "javascript:alert(1)", None, "https://docs.python.org/3/library/json.html"]
    assert brains.parse_pplx_sources({"citations": cit}) == [
        {"n": 1, "title": "example.com", "url": "https://example.com/page1", "site": "example.com"},
        {"n": 4, "title": "docs.python.org", "url": "https://docs.python.org/3/library/json.html", "site": "docs.python.org"}]
    for data in ({}, {"search_results": []}, {"citations": []}, {"search_results": "x"}, None, [], {"citations": ["javascript:x"]}):
        assert brains.parse_pplx_sources(data) == [], data
    assert brains.source_url("https://a.b/c") == "https://a.b/c" and brains.source_url("http://a.b") == "http://a.b"
    for bad in ("https://", "javascript:alert(1)", "data:text/html,x", "ftp://a.b/c", "", None, 7, ["https://a.b"]):
        assert brains.source_url(bad) is None, bad


# ---- the client: one POST per line, the key from its file, never shown ----
class FakePerplexity:
    """A local HTTP server that answers like api.perplexity.ai/chat/completions; what it was sent is kept in `seen`."""

    def __init__(self, reply="Here is the answer [1].", search_results=None, citations=None, code=200):
        self.reply, self.search_results, self.citations, self.code, self.seen = reply, search_results, citations, code, []
        fake = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                fake.seen.append({"path": self.path, "auth": self.headers.get("Authorization"), "body": body})
                resp = {"choices": [{"message": {"content": fake.reply}}]}
                if fake.search_results is not None:
                    resp["search_results"] = fake.search_results
                if fake.citations is not None:
                    resp["citations"] = fake.citations
                b = json.dumps(resp).encode()
                self.send_response(fake.code)
                self.send_header("Content-Length", str(len(b)))
                self.end_headers()
                self.wfile.write(b)

        self.srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.srv.server_address[1]}"

    def stop(self):
        self.srv.shutdown()
        self.srv.server_close()


@pytest.fixture
def fake():
    f = FakePerplexity()
    yield f
    f.stop()


def _brain(fake, tmp_path, key="pplx-test-key\n"):
    keyfile = tmp_path / "api-key"
    keyfile.write_text(key)
    return brains.PerplexityBrain(base_url=fake.base, key_file=str(keyfile))


def test_the_brain_posts_chat_completions_with_the_file_key_the_model_and_the_system_first(fake, tmp_path):
    brain = _brain(fake, tmp_path)
    text, sources = brain.chat("You are the Coordinator.", [{"role": "user", "content": "hi"}], model="sonar-pro")
    req = fake.seen[0]
    assert (req["path"], req["auth"], req["body"]["model"]) == ("/chat/completions", "Bearer pplx-test-key", "sonar-pro")
    assert req["body"]["messages"] == [{"role": "system", "content": "You are the Coordinator."}, {"role": "user", "content": "hi"}]
    assert req["body"]["max_tokens"] == brains.PPLX_MAX_TOKENS
    assert (text, sources) == ("Here is the answer [1].", [])


def test_the_thinking_of_sonar_reasoning_pro_is_stripped_and_the_markers_stay(fake, tmp_path):
    fake.reply, fake.search_results = "<think>long reasoning</think>The actual answer [1].", [{"title": "Wikipedia", "url": WIKI["url"]}]
    text, sources = _brain(fake, tmp_path).chat("sys", [{"role": "user", "content": "q"}])
    assert text == "The actual answer [1]." and sources == [WIKI]
    assert fake.seen[0]["body"]["model"] == "sonar-reasoning-pro", "the default model"


def test_without_a_key_the_note_is_exactly_the_agreed_wording_and_nothing_is_called(fake, tmp_path):
    """No file, an empty file: BrainError "Perplexity is not set up (no API key on this machine)" — no path, no crash."""
    for name, content in (("missing", None), ("empty", "\n  \n")):
        if content is not None:
            (tmp_path / name).write_text(content)
        brain = brains.PerplexityBrain(base_url=fake.base, key_file=str(tmp_path / name))
        with pytest.raises(brains.BrainError) as e:
            brain.chat("sys", [{"role": "user", "content": "q"}])
        assert str(e.value) == NOT_SET_UP
    assert fake.seen == []


@pytest.mark.parametrize("code, note", [(401, "Perplexity refused the key"), (403, "Perplexity refused the key"), (500, "HTTP 500")])
def test_a_refused_key_and_other_http_errors_are_plain_notes(fake, tmp_path, code, note):
    fake.code = code
    with pytest.raises(brains.BrainError) as e:
        _brain(fake, tmp_path).chat("sys", [{"role": "user", "content": "q"}])
    assert str(e.value) == note


def test_the_key_never_appears_in_an_answer_its_sources_or_any_error(fake, tmp_path, monkeypatch):
    fake.search_results = [{"title": "Test", "url": "https://test.com"}]
    brain = _brain(fake, tmp_path, "super-secret-pplx-key\n")
    text, sources = brain.chat("sys", [{"role": "user", "content": "q"}])
    assert "super-secret-pplx-key" not in json.dumps({"text": text, "sources": sources})
    fake.code = 401
    with pytest.raises(brains.BrainError) as e:
        brain.chat("sys", [{"role": "user", "content": "q"}])
    assert "super-secret-pplx-key" not in str(e.value)

    def boom(req, timeout=None):   # a library error that quotes the request's header
        raise RuntimeError(f"connection reset while sending Bearer super-secret-pplx-key to {req.full_url}")
    monkeypatch.setattr(brains.urllib.request, "urlopen", boom)
    with pytest.raises(brains.BrainError) as e:
        brain.chat("sys", [{"role": "user", "content": "q"}])
    assert "super-secret-pplx-key" not in str(e.value) and "RuntimeError" in str(e.value)


def test_the_key_file_is_under_home_and_pictures_become_openai_image_url_parts():
    assert brains.pplx_key_path("/home/x") == "/home/x/.config/perplexity/api-key"
    blocks = [{"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": "AAAA"}}, {"type": "text", "text": "x"}]
    assert brains.openai_image_parts(blocks) == [{"type": "image_url", "image_url": {"url": "data:image/png;base64,AAAA"}}]


# ---- through the shell: the gate on the live desktop, the chat, the sources, the model switch, the fallback ----
@pytest.fixture
def pplx(shell):  # noqa: F811
    """The shell with its Perplexity pointed at a fake, the key where the live shell reads it (<home>/.config/perplexity/api-key)."""
    f = FakePerplexity(reply="<think>weighing it</think>Zirconia is fine [1][3].",
                       search_results=[{"title": "Wikipedia", "url": WIKI["url"]}, {"title": "bad", "url": "javascript:alert(1)"},
                                       {"title": "MDN", "url": MDN["url"]}])
    app = shell["app"]
    assert app.pplx.key_file == brains.pplx_key_path(str(shell["tmp"])) and app.pplx.base_url == brains.PPLX_BASE_URL
    keyfile = shell["tmp"] / ".config" / "perplexity" / "api-key"
    keyfile.parent.mkdir(parents=True, exist_ok=True)
    keyfile.write_text("pplx-test-key\n")
    app.pplx = brains.PerplexityBrain(base_url=f.base, key_file=str(keyfile))
    yield dict(shell, fake=f, keyfile=keyfile)
    f.stop()


def _work(s):
    """A work-only desktop (facets.work_only: "copy as work only") becomes the active one."""
    assert _post(s["base"] + "/api/desktops/fork", {"preset": "work"})[0] == 200


def _private(s):
    assert _post(s["base"] + "/api/desktops/fork", {"id": "default", "preset": "private"})[0] == 200


def _menus(s):
    return _state(s)["brains"]["menus"]


def _has_pplx(menus):
    return {k: "perplexity" in {o["id"] for o in m} for k, m in menus.items()}


def _chat(s, cid="companion"):
    return _json(s["base"] + "/api/persona-chat/" + cid)[1]


def _send(s, cid, text, **kw):
    return _post(s["base"] + f"/api/persona-chat/{cid}/send", {"text": text, **kw})


def _switch(s, key, bid="perplexity"):
    return _post(s["base"] + "/api/persona-brain", {"persona": key, "brain": bid})


def test_perplexity_is_offered_to_every_persona_on_every_desktop(pplx):
    everyone = {"coordinator": True, "companion": True, "legal": True, "designer": True, "coder": True}
    assert _has_pplx(_menus(pplx)) == everyone, "Mixed"
    _work(pplx)
    menus = _menus(pplx)
    assert _has_pplx(menus) == everyone, "work only"
    p = {o["id"]: o for o in menus["companion"]}["perplexity"]
    assert (p["on"], p["disabled"], p["why"], p["models"], p["active_model"]) == (False, False, None, MODELS, "sonar-reasoning-pro")
    assert [o["id"] for o in menus["legal"]] == ["fleet", "lmstudio", "z8", "perplexity"]
    _private(pplx)
    assert _has_pplx(_menus(pplx)) == everyone, "private only"


def test_a_persona_on_perplexity_shows_it_everywhere_the_shell_looks(pplx):
    """Tile, chat view, menu and dot follow her brain (the review's HIGH 3: every caller asks the Store)."""
    code, r = _switch(pplx, "companion")
    assert code == 200 and r["ok"] and r["tab"] == "persona:companion", r
    t = _team(pplx)["persona:companion"]
    assert (t["brain"], t["own_brain"]) == ("perplexity", True)
    v = _chat(pplx)
    assert (v["brain"]["id"], v["brain"]["label"], v["own_brain"], v["light"]) == ("perplexity", "Perplexity", True, False)
    assert {o["id"]: o["on"] for o in _menus(pplx)["companion"]}["perplexity"] is True
    assert [(d["kind"], d["label"]) for d in _dots(pplx, "persona:companion")] == [("brain", "Perplexity")]
    _private(pplx)   # on every desktop
    assert _team(pplx)["persona:companion"]["brain"] == "perplexity" and _chat(pplx)["brain"]["id"] == "perplexity"


def test_perplexity_gets_her_system_prompt_and_her_chat_only_never_a_project_name(pplx):
    """Q-1300-PII: like Azure's branch, no project names; the request is the system prompt and the chat."""
    _switch(pplx, "companion")
    _send(pplx, "companion", "what is zirconia")
    req = pplx["fake"].seen[0]
    assert (req["path"], req["auth"], req["body"]["model"]) == ("/chat/completions", "Bearer pplx-test-key", "sonar-reasoning-pro")
    system, *rest = req["body"]["messages"]
    assert system["role"] == "system" and "You are Companion" in system["content"] and "START SESSION:" in system["content"]
    assert "The user's projects" not in system["content"] and "cfg-agent-fleet" not in system["content"]
    assert rest == [{"role": "user", "content": "what is zirconia"}]
    assert "pplx-test-key" not in json.dumps(_chat(pplx)) + json.dumps(_state(pplx))


def test_her_answer_keeps_the_markers_drops_the_thinking_and_carries_only_http_sources_into_her_chat(pplx):
    """Q-PPLX-SOURCES: stored on the entry (they survive a reload); a javascript: URL from the API never reaches the page."""
    _switch(pplx, "companion")
    _send(pplx, "companion", "zirconia?")
    last = _chat(pplx)["messages"][-1]
    assert (last["role"], last["text"], last["brain"], last["sources"]) == ("assistant", "Zirconia is fine [1][3].", "perplexity", [WIKI, MDN])
    assert "javascript" not in json.dumps(last)
    pplx["fake"].search_results, pplx["fake"].reply = None, "No sources this time."
    _send(pplx, "companion", "and?")
    last = _chat(pplx)["messages"][-1]
    assert last["text"] == "No sources this time." and "sources" not in last


def test_the_model_is_switched_in_her_menu_remembered_across_a_restart_and_junk_refused(pplx):
    _switch(pplx, "companion")
    assert _post(pplx["base"] + "/api/pplx-model", {"persona": "companion", "model": "sonar-pro"}) == (200, {"ok": True})
    assert {o["id"]: o for o in _menus(pplx)["companion"]}["perplexity"]["active_model"] == "sonar-pro"
    _send(pplx, "companion", "hi")
    assert pplx["fake"].seen[-1]["body"]["model"] == "sonar-pro"
    again = server.App(pplx["cfg"]).build_state()["brains"]["menus"]
    assert {o["id"]: o for o in again["companion"]}["perplexity"]["active_model"] == "sonar-pro"
    assert {o["id"]: o for o in again["coder"]}["perplexity"]["active_model"] == "sonar-reasoning-pro"
    for body in ({"persona": "companion", "model": "gpt-4"}, {"persona": "nobody", "model": "sonar"}, {"persona": "companion"}, {}):
        code, r = _post(pplx["base"] + "/api/pplx-model", body)
        assert code == 400 and r["ok"] is False and r["error"], (body, code, r)
    assert _post(pplx["base"] + "/api/pplx-model", {"persona": "nobody", "model": "sonar"})[1]["error"] == "unknown persona"


def test_a_switch_from_the_fleet_to_perplexity_seeds_nothing_of_the_coordinators_chat(pplx):
    """Q-1300-PII: nothing beyond her system prompt and her own chat — unlike a switch to LM Studio
    (test_a_switch_mid_chat_hands_the_new_brain_the_coordinator_chat_so_far), the Coordinator tab's lines stay out."""
    code, r = _switch(pplx, "companion")
    assert code == 200 and r["ok"] and r["handed"] is False, r
    v = _chat(pplx)
    assert [m["text"] for m in v["messages"] if m["role"] != "note"] == [], v["messages"]
    note = v["messages"][-1]
    assert note["role"] == "note" and "Perplexity" in note["text"] and "chat so far" not in note["text"] and "Coordinator" in note["text"]
    _send(pplx, "companion", "shorter please")
    msgs = pplx["fake"].seen[0]["body"]["messages"]
    assert [m["role"] for m in msgs] == ["system", "user"] and msgs[1]["content"] == "shorter please"
    assert "toast" not in json.dumps(msgs), "the Coordinator's transcript (TRANSCRIPT) never reaches Perplexity"


def test_pictures_go_to_perplexity_as_image_url_data_uris_text_files_inline_and_the_rest_is_named(pplx):
    _switch(pplx, "companion")
    _, t = _upload(pplx["base"], "notes.txt", b"remember the milk")
    _, p = _upload(pplx["base"], "shot.png", PNG)
    code, r = _send(pplx, "companion", "and?", files=[t["ref"], p["ref"]])
    content = pplx["fake"].seen[-1]["body"]["messages"][-1]["content"]
    assert code == 200 and [c["type"] for c in content] == ["text", "image_url"], content
    assert "[file notes.txt]\nremember the milk" in content[0]["text"] and content[0]["text"].endswith("and?")
    url = content[1]["image_url"]["url"]
    assert url.startswith("data:image/png;base64,") and base64.b64decode(url.split(",", 1)[1]) == PNG
    assert not any("not passed" in m["text"] for m in _chat(pplx)["messages"] if m["role"] == "note")
    _, b = _upload(pplx["base"], "blob.bin", b"\x00\x01\x02\x03binary")
    _send(pplx, "companion", "this?", files=[b["ref"]])
    notes = [m["text"] for m in _chat(pplx)["messages"] if m["role"] == "note" and "not passed" in m["text"]]
    assert notes == ["Files not passed to Perplexity: blob.bin — not a text file or a picture"], notes
    assert pplx["fake"].seen[-1]["body"]["messages"][-1]["content"] == "this?"


def test_without_a_key_file_her_chat_says_perplexity_is_not_set_up_and_nothing_is_called(pplx):
    _switch(pplx, "companion")
    pplx["keyfile"].unlink()
    _send(pplx, "companion", "hi")
    last = _chat(pplx)["messages"][-1]
    assert (last["role"], last["text"]) == ("note", f"Perplexity did not answer: {NOT_SET_UP}")
    assert pplx["fake"].seen == [] and str(pplx["keyfile"]) not in json.dumps(_chat(pplx))


def test_a_failing_perplexity_is_a_note_in_her_chat_and_nothing_falls_back(pplx):
    """Without a fallback brain (an installation's overlay may give one) a failure is the note, logged nowhere else."""
    pplx["fake"].code = 500
    _switch(pplx, "companion")
    _send(pplx, "companion", "hi")
    last = _chat(pplx)["messages"][-1]
    assert (last["role"], last["text"]) == ("note", "Perplexity did not answer: HTTP 500")
    assert len(pplx["fake"].seen) == 1 and pplx["model"].seen == [], "no other engine answered"
    assert not (pplx["tmp"] / "state" / "brain-failures.jsonl").exists()


def test_the_live_shell_reads_the_key_under_home_or_where_its_config_says_and_serves_the_page_half(shell):  # noqa: F811
    assert server.App(replace(shell["cfg"], pplx_key_file=str(shell["tmp"] / "elsewhere"))).pplx.key_file == str(shell["tmp"] / "elsewhere")
    assert server.config_from_args(["--port", "8441", "--pplx-key-file", "/k"]).pplx_key_file == "/k"
    code, ctype, body = _get(shell["base"] + "/pplx.js")
    assert code == 200 and "javascript" in ctype and b"sourceItems" in body
