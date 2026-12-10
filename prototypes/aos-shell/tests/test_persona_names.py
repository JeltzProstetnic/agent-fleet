"""The user names the personas (the DEV 2026-12-03: "My coder is now named <a name>"; Q-1327-1: renamable role names):
state/persona-names.json overrides the default names everywhere — the team, and the names listen mode listens for."""
import json
import threading
import urllib.request

import pytest

import server


def _server(tmp_path, names=None, raw=None):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    state = tmp_path / "state"
    state.mkdir()
    if names is not None:
        (state / "persona-names.json").write_text(json.dumps(names))
    if raw is not None:
        (state / "persona-names.json").write_text(raw)
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(state), port=0,
                        model_url="http://127.0.0.1:9", brain="openai")
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd


def _team(httpd):
    with urllib.request.urlopen(f"http://127.0.0.1:{httpd.server_address[1]}/api/state", timeout=20) as r:
        return {t["id"]: t for t in json.loads(r.read())["items"]["team"]}


def test_a_named_persona_carries_the_users_name_and_keeps_its_role(tmp_path):
    httpd = _server(tmp_path, {"coder": "Hans"})
    try:
        team = _team(httpd)
        app = httpd.RequestHandlerClass.app
    finally:
        httpd.shutdown()
    assert team["persona:coder"]["name"] == "Hans" and team["persona:coder"]["role"] == "Code and automation"
    assert team["persona:coordinator"]["name"] == "Coordinator"
    assert "Hans" in [t["name"] for t in app.team()] and "Coder" not in [t["name"] for t in app.team()]
    assert team["persona:coder"]["hail"] == "Hans", "what listen mode answers to"


@pytest.mark.parametrize("raw", ["{broken", "[1, 2]", "{\"coder\": \"\"}", "{\"coder\": \"" + "x" * 41 + "\"}"])
def test_a_broken_or_empty_name_falls_back_to_the_default(tmp_path, raw):
    httpd = _server(tmp_path, raw=raw)
    try:
        team = _team(httpd)
    finally:
        httpd.shutdown()
    assert team["persona:coder"]["name"] == "Coder"


def test_the_designer_is_arts_and_design_and_names_her_fields(tmp_path):
    """The DEV 2026-12-03: "Designer now named <a name>, subtitle Arts and Design instead of Design and visuals." and "she
    does writing (non scientific), music, ux, design, <a project>"."""
    httpd = _server(tmp_path)
    try:
        team = _team(httpd)
    finally:
        httpd.shutdown()
    designer = team["persona:designer"]
    assert designer["role"] == "Arts and Design"
    assert all(w in designer["line"].lower() for w in ("writing", "music", "ux", "design"))
    assert "give me a name" in designer["line"].lower()


def test_a_named_persona_no_longer_asks_for_a_name(tmp_path):
    httpd = _server(tmp_path, {"designer": "Iris", "coder": "Hans"})
    try:
        team = _team(httpd)
    finally:
        httpd.shutdown()
    assert team["persona:designer"]["name"] == "Iris" and team["persona:designer"]["role"] == "Arts and Design"
    for key in ("designer", "coder"):
        assert "name" not in team["persona:" + key]["line"].lower(), team["persona:" + key]["line"]
    assert team["persona:coordinator"]["line"] == "I run the projects and the sessions; you say what you want done."
