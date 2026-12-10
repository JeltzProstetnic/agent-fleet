"""CFG-1327 S2: the first run of AFOS (UN-091; docs/design/afos-alpha-scope-cfg1327.md §3, Q-1327-6 "UN-091 minimum").

Without state/onboarded AFOS shows the chat only, with the DON'T PANIC art every time (afleet.sh's own first-run art), and
walks four steps: the Coordinator (if it is not live, "Start the Coordinator" — fleet-session.sh start <config project>), the
fleet's technical onboarding in that chat (only while <fleet>/.setup-pending says afleet has not done it yet), "what may I
read" (only the sources that exist on this machine, the ssh hosts' probes among them, Q-1327-16), and a desk proposal with
the priorities; then the full desk. The pure half is aos/firstrun.py; the server's half GET/POST /api/firstrun and the
`firstrun` part of /api/state. No real session, no real home: a stub fleet-session.sh and a temp fleet."""
import json
import os
import stat
import threading
import urllib.error
import urllib.request

import pytest

import server
from aos import firstrun, infra

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))   # the fleet repository this checkout lives in
STUB = """#!/usr/bin/env bash
case "$1" in
  list) cat "$STUB/list.txt" 2>/dev/null ;;
  start) echo "$2: idle, pid 4242, context 3 %" >> "$STUB/list.txt"; echo "$*" >> "$STUB/calls.txt" ;;
  *) exit 2 ;;
esac
"""
AFLEET = """#!/usr/bin/env bash
    INITIAL_PROMPT=""
    if [[ -f "$TARGET_DIR/.setup-pending" ]]; then
        INITIAL_PROMPT=$(cat << 'DONTPANIC'

 ART LINE ONE
 ART LINE TWO

 Starting Agent Fleet.
DONTPANIC
)
    fi
"""


# ---------- the pure half ----------
def test_the_steps_in_order():
    s = firstrun.step_now
    assert firstrun.STEPS == ("coordinator", "technical", "read", "desk")
    assert s(False, {}, live=False, setup_pending=True) == "coordinator"
    assert s(False, {}, live=True, setup_pending=True) == "technical", "the fleet's own onboarding runs in the chat"
    assert s(False, {}, live=True, setup_pending=False) == "read", "afleet already did the technical part: skipped"
    assert s(False, {"read": "done"}, live=True, setup_pending=False) == "desk"
    assert s(False, {"read": "done", "desk": "done"}, live=True, setup_pending=False) is None
    assert s(True, {}, live=False, setup_pending=True) is None, "onboarded: no first run, whatever else is true"


def test_a_step_once_done_or_skipped_stays_behind():
    s = firstrun.step_now
    # the Coordinator seen live once: its session ending later does not send the user back to "Start the Coordinator"
    assert s(False, {"coordinator": "done"}, live=False, setup_pending=False) == "read"
    assert s(False, {"coordinator": "skipped"}, live=False, setup_pending=True) == "technical"
    assert s(False, {"coordinator": "skipped", "technical": "skipped"}, live=False, setup_pending=True) == "read"


def test_the_art_is_afleets_own(tmp_path):
    (tmp_path / "setup" / "scripts").mkdir(parents=True)
    (tmp_path / "setup" / "scripts" / "afleet.sh").write_text(AFLEET)
    assert firstrun.art(str(tmp_path)) == " ART LINE ONE\n ART LINE TWO\n\n Starting Agent Fleet."
    assert firstrun.art(str(tmp_path / "nowhere")) == firstrun.DONT_PANIC, "no afleet.sh: the copy kept here"
    # the copy here is afleet.sh's art as it is today, so the two never say different things
    assert firstrun.art(REPO) == firstrun.DONT_PANIC
    assert "██████╗" in firstrun.DONT_PANIC and firstrun.DONT_PANIC.rstrip().endswith("Starting Agent Fleet.")


def test_what_may_i_read_offers_only_what_exists():
    ins = [{"id": "profile", "label": "Your profile", "path": "/f/p.md", "exists": True, "state": "ask", "why": "who you are"},
           {"id": "contacts", "label": "Contacts", "path": "/f/c.md", "exists": False, "state": "ask", "why": "faces"},
           {"id": "documents", "label": "Document catalog", "path": "/f/d.md", "exists": False, "state": "ask", "why": "docs"}]
    out = firstrun.read_sources(ins, [], {})
    assert [x["id"] for x in out] == ["profile"], "a source that is not on this machine is not offered"
    hosts = [("alpha", "alpha.lan", 22), ("beta", "10.0.0.2", 2222)]
    out = firstrun.read_sources(ins, hosts, {"probes": "granted"})
    assert [x["id"] for x in out] == ["profile", "probes"]
    p = out[1]
    assert p["state"] == "granted" and "alpha" in p["why"] and "beta" in p["why"] and p["label"] == "Your machines"
    assert firstrun.read_sources(ins, hosts, {"probes": "allowed"})[1]["state"] == "granted", "S1's word for yes reads as granted"
    assert firstrun.read_sources(ins, hosts, {})[1]["state"] == "ask"


def test_the_desk_proposal():
    d = firstrun.desk_proposal({"projects": 3, "next": 0, "people": 12})
    assert [w["key"] for w in d] == list(firstrun.DESK_KEYS) == ["projects", "next", "people", "topics", "entertainment"]
    assert all(w["on"] for w in d), "Q-1327-17: neutral defaults, Entertainment and People shown"
    by = {w["key"]: w for w in d}
    assert "3 projects" in by["projects"]["note"] and "12 people" in by["people"]["note"]
    assert by["next"]["note"] and by["topics"]["label"] == "Documents" and by["next"]["label"] == "What's next"


def test_progress_is_a_small_file(tmp_path):
    p = str(tmp_path / "firstrun.json")
    assert firstrun.load(p) == {}
    (tmp_path / "firstrun.json").write_text("{broken")
    assert firstrun.load(p) == {}, "an unreadable file is a fresh start, never an error"
    assert firstrun.mark(p, "read", "done") == {"read": "done"}
    assert firstrun.mark(p, "coordinator", "skipped") == {"read": "done", "coordinator": "skipped"}
    assert json.loads((tmp_path / "firstrun.json").read_text()) == {"coordinator": "skipped", "read": "done"}
    with pytest.raises(ValueError):
        firstrun.mark(p, "nonsense", "done")


def test_the_view_says_where_we_are():
    v = firstrun.view(step="read", progress={"coordinator": "done"}, live=True, setup_pending=False, art="ART",
                      coordinator="fleet-home", sources=[{"id": "profile"}], desk=[{"key": "projects"}])
    assert v["active"] is True and v["step"] == "read" and v["art"] == "ART" and v["coordinator"] == "fleet-home"
    assert v["live"] is True and v["technical"] == "done" and v["sources"] == [{"id": "profile"}]
    assert [(x["id"], x["state"]) for x in v["steps"]] == [
        ("coordinator", "done"), ("technical", "done"), ("read", "now"), ("desk", "next")]
    assert firstrun.view(step=None) == {"active": False}


def test_probes_answer_to_the_first_runs_yes():
    assert infra.probes_allowed({"probes": "granted"}) is True and infra.probes_allowed({"probes": "declined"}) is False


# ---------- the server's half ----------
@pytest.fixture
def fresh(tmp_path, monkeypatch):
    """A fresh install: a minimal fleet with afleet.sh's first-run marker, the Coordinator not running, a stub fleet-session."""
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = tmp_path / "fs.sh"
    fs.write_text(STUB)
    fs.chmod(fs.stat().st_mode | stat.S_IEXEC)
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation", "setup/scripts"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile\n\n## Identity\n- **Name:** (Your Name)\n")
    (fleet / "setup" / "scripts" / "afleet.sh").write_text(AFLEET)
    (fleet / ".setup-pending").write_text("")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| fleet-home | P1 | — | `~/fleet-home` | x | w | config | active | n |\n"
        "| notes | P2 | — | `~/notes` | x | w | writing | active | n |\n")
    (tmp_path / "fleet-home").mkdir()
    (tmp_path / "notes").mkdir()
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        coordinator="fleet-home", fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "app": httpd.RequestHandlerClass.app, "tmp": tmp_path,
           "fleet": fleet, "state": tmp_path / "state"}
    httpd.shutdown()


def get(base, path):
    with urllib.request.urlopen(base + path, timeout=30) as r:
        return json.loads(r.read())


def post(base, path, body):
    req = urllib.request.Request(base + path, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def test_a_fresh_install_starts_at_the_coordinator(fresh):
    v = get(fresh["base"], "/api/firstrun")
    assert v["active"] is True and v["step"] == "coordinator" and v["live"] is False and v["coordinator"] == "fleet-home"
    assert v["art"] == " ART LINE ONE\n ART LINE TWO\n\n Starting Agent Fleet.", "afleet.sh's art, every time"
    assert v["technical"] == "pending"
    s = get(fresh["base"], "/api/state")
    assert s["first_run"] is True and s["firstrun"]["step"] == "coordinator" and s["firstrun"]["art"] == v["art"]


def test_start_the_coordinator_then_the_technical_part_then_what_may_i_read(fresh):
    b = fresh["base"]
    code, r = post(b, "/api/session/fleet-home/start", {})
    assert code == 200 and r["ok"] is True
    assert "start fleet-home" in (fresh["tmp"] / "calls.txt").read_text(), "fleet-session.sh start <config project>"
    v = get(b, "/api/firstrun")
    assert v["step"] == "technical" and v["live"] is True and v["technical"] == "pending"
    assert firstrun.load(str(fresh["state"] / "firstrun.json")) == {"coordinator": "done"}, "seen live: done for good"
    # the Coordinator's first-run refinement ends by deleting .setup-pending (global/foundation/first-run-refinement.md)
    os.remove(fresh["fleet"] / ".setup-pending")
    v = get(b, "/api/firstrun")
    assert v["step"] == "read" and v["technical"] == "done"
    # the session ends: the user is not sent back to the start
    (fresh["tmp"] / "list.txt").write_text("")
    fresh["app"]._cache.pop("sessions", None)
    assert get(b, "/api/firstrun")["step"] == "read"


def test_start_from_the_first_run_is_the_chats_own_start(fresh):
    b = fresh["base"]
    before = (fresh["fleet"] / "registry.md").read_text()
    assert post(b, "/api/firstrun", {"op": "start"}) == (200, {"ok": True, "step": "technical"})
    assert "start fleet-home" in (fresh["tmp"] / "calls.txt").read_text()
    assert (fresh["fleet"] / "registry.md").read_text() == before, "an existing registry is never touched"


def test_a_fresh_template_has_no_registry_yet_so_the_first_run_writes_afleets_minimal_one(fresh):
    """A fresh template install has no registry.md until af runs (afleet-lib.sh parse_registry writes a minimal one, or the
    fleet's first-run refinement does), but fleet-session.sh start resolves the project from it: "Start the Coordinator"
    writes the same minimal registry — the config project only — before it starts it."""
    b = fresh["base"]
    os.remove(fresh["fleet"] / "registry.md")
    fresh["app"]._cache.clear()
    code, r = post(b, "/api/firstrun", {"op": "start"})
    assert code == 200 and r["ok"] is True and r["step"] == "technical", r
    reg = (fresh["fleet"] / "registry.md").read_text()
    assert "| fleet-home | P1 | — | `~/fleet` |" in reg and "| meta | active |" in reg, reg
    assert reg.count("\n| ") == 2, "the header row and the config project only"
    assert "start fleet-home" in (fresh["tmp"] / "calls.txt").read_text()
    assert [p["name"] for p in get(b, "/api/state")["items"]["projects"]] == ["fleet-home"]


def test_a_start_that_fails_says_why_and_stays_at_the_coordinator(fresh):
    b = fresh["base"]
    (fresh["tmp"] / "fs.sh").write_text("#!/usr/bin/env bash\n[ \"$1\" = list ] && exit 0\necho 'no claude here' >&2; exit 2\n")
    code, r = post(b, "/api/firstrun", {"op": "start"})
    assert code == 200 and r["ok"] is False and r["step"] == "coordinator" and r["error"], r


def test_read_offers_only_the_sources_on_this_machine(fresh):
    b = fresh["base"]
    os.remove(fresh["fleet"] / ".setup-pending")
    assert post(b, "/api/firstrun", {"op": "skip", "step": "coordinator"})[0] == 200
    v = get(b, "/api/firstrun")
    assert v["step"] == "read" and [x["id"] for x in v["sources"]] == ["profile"], v["sources"]
    assert all(x["exists"] for x in v["sources"]) and all(x["persisted"] and x["processed"] for x in v["sources"])
    # with machines in ~/.ssh/config, may the Infrastructure panel check that they answer (Q-1327-16)
    (fresh["tmp"] / ".ssh").mkdir()
    (fresh["tmp"] / ".ssh" / "config").write_text("Host alpha\n  HostName alpha.lan\nHost *\n  User x\n")
    v = get(b, "/api/firstrun")
    assert [x["id"] for x in v["sources"]] == ["profile", "probes"] and "alpha" in v["sources"][1]["why"]
    assert post(b, "/api/permission", {"source": "probes", "state": "granted"})[0] == 200
    assert post(b, "/api/permission", {"source": "profile", "state": "granted"})[0] == 200
    v = get(b, "/api/firstrun")
    assert {x["id"]: x["state"] for x in v["sources"]} == {"profile": "granted", "probes": "granted"}
    assert infra.probes_allowed(json.loads((fresh["state"] / "permissions.json").read_text())) is True
    assert v["sources"][0]["summary"]["headings"], "allowed: what it would take from it"


def test_skipping_the_coordinator_and_the_technical_part(fresh):
    b = fresh["base"]
    assert post(b, "/api/firstrun", {"op": "skip", "step": "coordinator"}) == (200, {"ok": True, "step": "technical"})
    assert post(b, "/api/firstrun", {"op": "skip", "step": "technical"}) == (200, {"ok": True, "step": "read"})
    assert get(b, "/api/firstrun")["step"] == "read"
    assert (fresh["fleet"] / ".setup-pending").exists(), "skipping in AFOS leaves the fleet's own marker alone"


def test_the_desk_step_hides_what_was_unticked_and_ends_the_first_run(fresh):
    b = fresh["base"]
    os.remove(fresh["fleet"] / ".setup-pending")
    post(b, "/api/firstrun", {"op": "skip", "step": "coordinator"})
    assert post(b, "/api/firstrun", {"op": "read"}) == (200, {"ok": True, "step": "desk"})
    v = get(b, "/api/firstrun")
    assert v["step"] == "desk" and [w["key"] for w in v["desk"]] == list(firstrun.DESK_KEYS)
    assert "2 projects" in v["desk"][0]["note"]
    code, r = post(b, "/api/firstrun", {"op": "desk", "hide": ["entertainment", "chat", "bogus"]})
    assert code == 200 and r == {"ok": True, "step": None}
    assert (fresh["state"] / "onboarded").exists()
    assert get(b, "/api/firstrun") == {"active": False}
    s = get(b, "/api/state")
    assert s["first_run"] is False and s["firstrun"] == {"active": False}
    assert s["areas"]["entertainment"]["hidden"] is True, "unticked: hidden on this desktop"
    assert s["areas"]["chat"]["hidden"] is False and s["areas"]["projects"]["hidden"] is False, "only desk widgets, never the chat"


def test_run_onboarding_again_restarts_the_first_run(fresh):
    b = fresh["base"]
    os.remove(fresh["fleet"] / ".setup-pending")
    post(b, "/api/firstrun", {"op": "skip", "step": "coordinator"})
    post(b, "/api/firstrun", {"op": "read"})
    post(b, "/api/firstrun", {"op": "desk", "hide": []})
    assert get(b, "/api/state")["first_run"] is False
    assert post(b, "/api/firstrun", {"op": "restart"}) == (200, {"ok": True, "step": "coordinator"})
    assert not (fresh["state"] / "onboarded").exists() and firstrun.load(str(fresh["state"] / "firstrun.json")) == {}
    assert get(b, "/api/state")["firstrun"]["step"] == "coordinator"


def test_what_the_server_refuses(fresh):
    b = fresh["base"]
    assert post(b, "/api/firstrun", {"op": "nonsense"})[0] == 400
    assert post(b, "/api/firstrun", {"op": "skip", "step": "desk"})[0] == 400, "only the Coordinator and the technical part are skipped"
    assert post(b, "/api/firstrun", {"op": "desk", "hide": "entertainment"})[0] == 400
    assert get(b, "/api/firstrun")["step"] == "coordinator", "nothing changed"
