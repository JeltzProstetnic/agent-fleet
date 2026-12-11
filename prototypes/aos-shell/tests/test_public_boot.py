"""CFG-1327 S1: the public AFOS boots and serves without any owner overlay (docs/design/afos-alpha-scope-cfg1327.md §4).

A clean HOME, a minimal fleet (a registry with one project, the Coordinator's), no owner package in force: every page and
every read the page makes answers 200, the team is the five roles under their role names, the page carries the release
label and no owner script, and — where the fleet's leak vocabulary is at hand (setup/config/template-push.conf: the cfg
repo, never the template) — no response and no static file holds a word of it. Runs in the public template as it is."""
import json
import os
import re
import socket
import threading
import urllib.error
import urllib.request

import pytest

import server
from aos import infra, overlay
from aos.version import TITLE, VERSION

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
CONF = os.path.join(ROOT, "..", "..", "setup", "config", "template-push.conf")
GETS = ("/", "/api/state", "/api/fleet-state", "/api/persona", "/api/afos-alive", "/api/chat-colours", "/api/voice/status",
        "/api/assistant/devices", "/api/board", "/api/calendar", "/api/apps", "/api/tree", "/api/logo", "/api/console",
        "/api/deps", "/api/dock", "/api/here", "/api/home", "/api/infra", "/api/infrastructure", "/api/performance",
        "/api/messages", "/api/services", "/api/session/fleet-home", "/api/firstrun",
        "/api/art/persona%3Acoordinator.svg", "/api/art/persona%3Acompanion.svg", "/api/persona-chat/companion")
ROLES = [("persona:coordinator", "Coordinator"), ("persona:companion", "Companion"), ("persona:designer", "Designer"),
         ("persona:coder", "Coder"), ("persona:legal", "Legal advisor")]


def vocabulary():
    """The leak gate's words for AFOS: personal_patterns + afos_patterns of template-push.conf, as one regex; None in the
    template (the conf is the cfg repo's own)."""
    try:
        text = open(CONF, encoding="utf-8").read()
    except OSError:
        return None
    parts = [m.group(1) for m in re.finditer(r"^(?:personal|afos)_patterns=(.+)$", text, re.M)]
    # grep -E → Python: the patterns are plain ERE (\b, classes, alternation), which Python reads the same way
    return re.compile("|".join(parts)) if parts else None


@pytest.fixture
def public(tmp_path, monkeypatch):
    # /api/infra and /api/performance list this host's tmux sessions and disks even on a test copy: what this machine runs
    # is not what AFOS ships, so the host's commands answer nothing here
    monkeypatch.setattr(infra, "_run", lambda *a, **k: "")
    # nor the host's AFD: its leases name the projects running on this machine (AFD_* from the caller's environment)
    monkeypatch.setattr(infra, "_afd_get", lambda *a, **k: None)
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation", "dms/catalogs"):
        (fleet / d).mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| fleet-home | P1 | — | `~/fleet-home` | x | w | config | active | n |\n")
    (tmp_path / "fleet-home").mkdir()
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        coordinator="fleet-home", fleet_session="/bin/false", remote_session="/bin/false")
    assert cfg.owner is False, "a Config is the public AFOS unless told otherwise"
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "app": httpd.RequestHandlerClass.app}
    httpd.shutdown()


def get(url):
    with urllib.request.urlopen(url, timeout=30) as r:
        return r.status, r.read()


def test_the_command_line_defaults_follow_the_repository(monkeypatch, tmp_path):
    """A fresh install runs from wherever the fleet repository lives and is called: the fleet root is two levels above
    prototypes/aos-shell, the Coordinator's project is that repository's name; the overlay is used where the checkout has
    one, and --public / AOS_PUBLIC=1 says no."""
    for k in ("AOS_FLEET_ROOT", "AOS_COORDINATOR", "AOS_PUBLIC", "AOS_STATE"):
        monkeypatch.delenv(k, raising=False)
    cfg = server.config_from_args(["--port", "0", "--state-dir", str(tmp_path / "s")])
    repo = os.path.dirname(os.path.dirname(ROOT))
    assert (cfg.fleet_root, cfg.coordinator, cfg.owner) == (repo, os.path.basename(repo), True)
    assert server.config_from_args(["--port", "0", "--public"]).owner is False
    monkeypatch.setenv("AOS_PUBLIC", "1")
    assert server.config_from_args(["--port", "0"]).owner is False
    assert server.config_from_args(["--port", "0", "--coordinator", "home"]).coordinator == "home"


def test_no_owner_overlay_in_force(public):
    assert public["app"].owner == {} and overlay.active() == {}


def test_every_read_answers(public):
    bad = {}
    for p in GETS:
        try:
            st, _ = get(public["base"] + p)
        except urllib.error.HTTPError as e:
            st = e.code
        if st != 200:
            bad[p] = st
    assert bad == {}, f"the public AFOS must answer every read: {bad}"


def test_the_five_roles(public):
    st, body = get(public["base"] + "/api/state")
    team = [(t["id"], t["name"]) for t in json.loads(body)["items"]["team"]]
    assert sorted(team) == sorted(ROLES) and team[0] == ROLES[0], team
    assert json.loads(body)["listen_label"] == "Listen mode"
    assert json.loads(body)["desk_presets"]["work"]["name"] == "Work"


def test_a_clean_home_starts_with_the_first_run(public):
    """CFG-1327 S2 (UN-091): no state/onboarded — the first run, the chat only (the page draws it from `firstrun`): the
    Coordinator is not live here, so its step comes first; the DON'T PANIC art; "what may I read" offers only what exists on
    this machine (nothing in this bare fleet), and every source the account panel lists lies inside this fleet — never
    another installation's paths."""
    _, body = get(public["base"] + "/api/state")
    s = json.loads(body)
    fr = s["firstrun"]
    assert s["first_run"] is True and fr["active"] is True and fr["step"] == "coordinator" and fr["live"] is False, fr
    assert fr["coordinator"] == "fleet-home" and "Starting Agent Fleet." in fr["art"]
    assert fr["sources"] == [] and fr["technical"] == "done", "no source here, and no .setup-pending: afleet's part is done"
    assert [w["key"] for w in fr["desk"]] == ["projects", "next", "people", "topics", "entertainment"]
    root = public["app"].cfg.fleet_root
    assert s["insight"] and all(x["path"].startswith(root + os.sep) for x in s["insight"]), s["insight"]
    _, again = get(public["base"] + "/api/firstrun")
    assert json.loads(again) == fr


def test_the_page_is_the_release_without_owner_scripts(public):
    _, html = get(public["base"] + "/")
    html = html.decode()
    assert f"<title>{TITLE}</title>" in html and f"<small>{VERSION}</small>" in html and VERSION == "alpha 0.1"
    scripts = re.findall(r'<script src="(/[^"]+)"', html)
    for s in scripts:   # every script the page loads is served
        assert get(public["base"] + s)[0] == 200, s
    assert len(scripts) > 30


def test_no_owner_word_in_any_answer_or_static_file(public):
    rx = vocabulary()
    if rx is None:
        pytest.skip("the leak vocabulary is the cfg repo's (setup/config/template-push.conf); the template has none to leak")
    hits, host = {}, socket.gethostname()
    for p in GETS:
        try:
            _, body = get(public["base"] + p)
        except urllib.error.HTTPError:
            continue
        # this machine's own name is in some answers (the machine chip): on a user's machine it is theirs, not a leak
        m = rx.search(body.decode("utf-8", "replace").replace(host, "this-host"))
        if m:
            hits[p] = m.group(0)
    static = os.path.join(ROOT, "static")
    for f in sorted(os.listdir(static)):
        if f in ("elsadev.js", "elsadev-ui.js"):   # the owner's page scripts: never served to the public page, never shipped
            continue
        m = rx.search(open(os.path.join(static, f), encoding="utf-8", errors="replace").read())
        if m:
            hits["static/" + f] = m.group(0)
    assert hits == {}, f"owner words in the public AFOS: {hits}"
