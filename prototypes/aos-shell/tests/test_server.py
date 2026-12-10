import json
import threading
import urllib.error
import urllib.request

import pytest

import server
from aos import model


def test_refuses_non_loopback_bind():
    with pytest.raises(ValueError):
        server.check_bind("0.0.0.0")
    server.check_bind("127.0.0.1")


def test_host_header_check():
    assert server.host_ok("127.0.0.1:8431", 8431)
    assert server.host_ok("localhost:8431", 8431)
    assert not server.host_ok("evil.example:8431", 8431)
    assert not server.host_ok(None, 8431)


def test_model_request_body_and_unavailable():
    body = model.build_request([{"role": "user", "content": "hi"}], "local-model")
    assert body["model"] == "local-model"
    assert body["messages"][0]["content"] == "hi"
    c = model.ModelClient("http://127.0.0.1:9", "m", timeout=0.3)
    assert c.available() is False


@pytest.fixture
def live(tmp_path, monkeypatch):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "dms" / "catalogs").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| demo | P1 | — | `~/demo` | x | w | code | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text(
        "## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n| P1 | Ann Ex | Friend | Active | |\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"),
                        port=0, model_url="http://127.0.0.1:9", brain="openai")
    httpd = server.make_server(cfg)
    t = threading.Thread(target=httpd.serve_forever, daemon=True)
    t.start()
    yield f"http://127.0.0.1:{httpd.server_address[1]}"
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return r.status, r.headers.get("Content-Type"), r.read()


def _post(url, obj, ctype="application/json"):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": ctype})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


def test_state_endpoint_shapes(live):
    status, ctype, body = _get(live + "/api/state")
    assert status == 200 and "json" in ctype
    st = json.loads(body)
    assert [p["name"] for p in st["items"]["projects"]] == ["demo"]
    assert st["items"]["people"][0]["name"] == "Ann Ex"
    assert {p["name"] for p in st["items"]["team"]} >= {"Coordinator", "Companion"}   # the public role names (Q-1327-1)
    assert all(isinstance(p["seed"], int) for g in st["items"].values() for p in g)
    assert set(st["areas"]) >= {"chat", "team", "projects", "people", "topics", "next", "entertainment"}
    assert st["brain"] == {"kind": "openai", "live": False, "name": "OpenAI-compatible endpoint http://127.0.0.1:9"}


def test_art_endpoint_serves_svg(live):
    status, ctype, body = _get(live + "/api/art/project:demo.svg")
    assert status == 200 and ctype.startswith("image/svg+xml")
    assert body.startswith(b"<svg")


def test_signal_changes_weight_and_reseed_changes_art(live):
    before = json.loads(_get(live + "/api/state")[2])["items"]["projects"][0]["weight"]
    _post(live + "/api/signal", {"item": "project:demo", "op": "grow"})
    after = json.loads(_get(live + "/api/state")[2])["items"]["projects"][0]["weight"]
    assert after > before
    a1 = _get(live + "/api/art/project:demo.svg")[2]
    _post(live + "/api/reseed", {"item": "project:demo"})
    assert _get(live + "/api/art/project:demo.svg")[2] != a1


def test_reset_layout_forgets_learned_weights(live):
    before = json.loads(_get(live + "/api/state")[2])["items"]["projects"][0]["weight"]
    _post(live + "/api/signal", {"item": "project:demo", "op": "grow"})
    _post(live + "/api/reset-layout", {})
    assert json.loads(_get(live + "/api/state")[2])["items"]["projects"][0]["weight"] == before


def test_state_has_document_categories(live):
    st = json.loads(_get(live + "/api/state")[2])
    assert st["categories"] == []


def test_post_requires_json(live):
    with pytest.raises(urllib.error.HTTPError) as e:
        _post(live + "/api/signal", {"item": "project:demo", "op": "grow"}, ctype="text/plain")
    assert e.value.code == 415


def test_chat_never_applies_a_layout_command_itself(live):
    # CFG-1367 (the DEV 2026-12-08, option (a)): "make the team smaller" was applied as "Done — team shrink." and never sent
    before = json.loads(_get(live + "/api/state")[2])["areas"]
    for line in ("make the team smaller", "people bigger", "tell me a joke"):
        r = _post(live + "/api/chat", {"text": line})
        assert "applied" not in r and r["reply"] and "Done" not in r["reply"], (line, r)
        assert "layout sentences" not in r["reply"], "the no-model reply no longer offers layout sentences"
    assert json.loads(_get(live + "/api/state")[2])["areas"] == before
