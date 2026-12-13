"""A test copy of aos-shell (any port but the live 8431) never acts on the PC (2026-12-03, Q-CITRIX-FIX).

The screenshot tour's close-click landed on the pinned "Citrix (Clean)" icon of the copy on :8432, which really started
it (and Audacity before it): /api/launch, /api/open, /api/fs-open and /api/media went straight to Windows.
"""
import json
import threading
import types
import urllib.request

import pytest

import server

HOST_ACTIONS = {"/api/launch": {"id": "app:1"}, "/api/open": {"id": "doc:1"},
                "/api/fs-open": {"id": "fs:1"}, "/api/media": {"op": "play-pause"}}


def _serve(tmp_path, monkeypatch, **extra):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", **extra)
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    acted = []
    rec = lambda what: (lambda arg: acted.append((what, arg)) or True)   # noqa: E731
    # the apps seam App.launch uses: kind (CFG-1469: None = no chat dock, start as before) and launch
    monkeypatch.setattr(app, "apps", types.SimpleNamespace(launch=rec("launch"), kind=lambda ident: None))
    monkeypatch.setattr(app, "open_doc", rec("open"))
    monkeypatch.setattr(app, "tree", types.SimpleNamespace(open=rec("fs-open")))
    monkeypatch.setattr(app, "media", types.SimpleNamespace(send=rec("media")))
    monkeypatch.setattr(app, "log_event", lambda ident, desk=None: None)   # desk: the clicking page's desktop (CFG-1478)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd, f"http://127.0.0.1:{httpd.server_address[1]}", acted


def _post(url, obj):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


def test_a_test_copy_refuses_every_host_action_and_logs_it(tmp_path, monkeypatch, capsys):
    httpd, base, acted = _serve(tmp_path, monkeypatch, host_actions=False)
    try:
        answers = {p: _post(base + p, body) for p, body in HOST_ACTIONS.items()}
    finally:
        httpd.shutdown()
    assert acted == []
    for p, a in answers.items():
        assert a["ok"] is False and "test copy" in a["error"], (p, a)
    out = capsys.readouterr().out
    for p in HOST_ACTIONS:
        assert f"refused on a test copy: {p}" in out


def test_the_live_copy_still_acts(tmp_path, monkeypatch):
    httpd, base, acted = _serve(tmp_path, monkeypatch)
    try:
        answers = [_post(base + p, body) for p, body in HOST_ACTIONS.items()]
    finally:
        httpd.shutdown()
    assert [a["ok"] for a in answers] == [True] * 4
    assert [w for w, _ in acted] == ["launch", "open", "fs-open", "media"]


@pytest.mark.parametrize("argv, acts", [([], True), (["--port", "8431"], True), (["--port", "8432"], False),
                                        (["--port", "0"], False)])
def test_only_the_live_port_acts_on_the_pc(argv, acts, tmp_path, monkeypatch):
    monkeypatch.delenv("AOS_PORT", raising=False)
    cfg = server.config_from_args(argv + ["--state-dir", str(tmp_path / "state")])
    assert cfg.host_actions is acts
