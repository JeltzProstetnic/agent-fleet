"""The fallback switch between the Z8's AFOS and a local one on the PC (CFG-1302 S2, design §1 and Q-1302-7: "auto after
60 s, back by click, no copy-back"): aos/here.py — the state file (~/.local/state/afos/here.json on the PC, 0600), the
state machine against a fake clock, the watch loop's glue with fake probes and a fake actor, and the server: GET /api/here
(the watcher's beat-free probe and the page's word), POST /api/here {"to": "z8"} (the one click back), `here` in
/api/fleet-state. No ssh, no tmux, no real switch: every probe and the actor are fakes."""
import json
import os
import stat
import threading
import urllib.error
import urllib.request

import pytest

import server
from aos import here

FS_STUB = "#!/usr/bin/env bash\ncase \"$1\" in list) cat \"$STUB/list.txt\" ;; *) exit 0 ;; esac\n"


# ── the state file ───────────────────────────────────────────────────────────────
def test_a_missing_or_broken_file_reads_as_a_fresh_state(tmp_path):
    p = tmp_path / "here.json"
    st = here.read_state(str(p))
    assert st["mode"] is None and st["want"] is None and st["z8_up"] is None and st["v"] == 1
    p.write_text("{not json")
    assert here.read_state(str(p))["mode"] is None, "a corrupt file is a fresh state, not a crash"
    p.write_text(json.dumps({"mode": "z8", "extra": 1}))
    st = here.read_state(str(p))
    assert st["mode"] == "z8" and st["extra"] == 1 and st["lost_since"] is None, "known keys default, unknown ones are kept"


def test_write_state_is_0600_in_a_0700_dir_and_atomic(tmp_path):
    p = tmp_path / "deep" / "afos" / "here.json"
    here.write_state(str(p), dict(here.fresh(), mode="local", since=1.5))
    assert stat.S_IMODE(p.stat().st_mode) == 0o600, "the switch state is the user's own (like the hands' tokens)"
    assert stat.S_IMODE(p.parent.stat().st_mode) == 0o700
    assert json.loads(p.read_text())["mode"] == "local"
    assert not [f for f in os.listdir(p.parent) if f != "here.json"], "no temp file left behind (rename)"


def test_request_records_the_click_and_refuses_other_targets(tmp_path):
    p = str(tmp_path / "here.json")
    here.write_state(p, dict(here.fresh(), mode="local", error="old"))
    st = here.request(p, "z8")
    assert st["want"] == "z8" and st["want_at"] and st["error"] is None, "a new click clears the last error"
    assert here.read_state(p)["want"] == "z8"
    with pytest.raises(ValueError):
        here.request(p, "nuc")


def test_the_cli_sets_and_gets_the_state(tmp_path, capsys):
    p = str(tmp_path / "here.json")
    here.main(["set", "--state", p, "mode=z8", "reason=cli", "since=now", "want=null", "z8_up=true", "lost_since=12.5"])
    st = here.read_state(p)
    assert st["mode"] == "z8" and st["reason"] == "cli" and st["want"] is None and st["z8_up"] is True
    assert isinstance(st["since"], float) and st["since"] > 1_700_000_000 and st["lost_since"] == 12.5
    capsys.readouterr()
    here.main(["get", "--state", p])
    assert json.loads(capsys.readouterr().out)["mode"] == "z8"
    with pytest.raises(SystemExit):
        here.main(["set", "--state", p, "nonsense"])
    assert here.read_state(p)["mode"] == "z8", "a bad assignment changes nothing"


# ── the state machine, against a fake clock ──────────────────────────────────────
UP = lambda: {"machine": "z8", "mode": None}   # noqa: E731
DOWN = lambda: None   # noqa: E731
BOOM = lambda: (_ for _ in ()).throw(AssertionError("this probe must not run"))   # noqa: E731


def test_in_z8_mode_the_pc_falls_back_only_after_60_s_without_the_z8():
    sw = here.Switcher(grace=60)
    st = dict(here.fresh(), mode="z8")
    st, a = sw.step(st, 1000.0, UP, BOOM)
    assert a is None and st["lost_since"] is None and st["z8_up"] is True and st["answering"] == "z8"
    st, a = sw.step(st, 1005.0, DOWN, BOOM)
    assert a is None and st["lost_since"] == 1005.0, "the first silence is noted, nothing moves"
    st, a = sw.step(st, 1040.0, DOWN, BOOM)
    assert a is None and st["lost_since"] == 1005.0, "35 s: still waiting"
    st, a = sw.step(st, 1064.9, DOWN, BOOM)
    assert a is None, "59.9 s: still waiting"
    st, a = sw.step(st, 1065.0, DOWN, BOOM)
    assert a == ("local", "auto") and st["z8_up"] is False, "60 s: the PC moves to its local AFOS by itself (Q-1302-7)"


def test_a_blip_shorter_than_the_grace_never_switches():
    sw = here.Switcher(grace=60)
    st = dict(here.fresh(), mode="z8")
    st, _ = sw.step(st, 1000.0, DOWN, BOOM)
    st, _ = sw.step(st, 1050.0, DOWN, BOOM)
    st, a = sw.step(st, 1055.0, UP, BOOM)
    assert a is None and st["lost_since"] is None and st["z8_up"] is True, "answering again clears the count"
    st, a = sw.step(st, 1070.0, DOWN, BOOM)
    assert a is None and st["lost_since"] == 1070.0, "a new silence counts from its own start"


def test_in_local_mode_nothing_switches_back_by_itself_and_the_z8_is_asked_every_15_s():
    sw = here.Switcher(grace=60, z8_every=15)
    asked = []

    def z8():
        asked.append(1)
        return {"machine": "z8"} if len(asked) != 2 else None
    st = dict(here.fresh(), mode="local", since=2000.0)
    st, a = sw.step(st, 2000.0, BOOM, z8)
    assert a is None and st["z8_up"] is True and st["z8_checked"] == 2000.0 and len(asked) == 1
    st, a = sw.step(st, 2005.0, BOOM, z8)
    assert len(asked) == 1, "not asked again within 15 s"
    st, a = sw.step(st, 2015.0, BOOM, z8)
    assert len(asked) == 2 and st["z8_up"] is False
    for t in range(2020, 2400, 5):
        st, a = sw.step(st, float(t), BOOM, z8)
        assert a is None, "back only by his click (Q-1302-7), never by the clock"
    assert st["z8_up"] is True


def test_a_click_is_the_next_action_and_a_click_for_where_we_are_is_dropped():
    sw = here.Switcher()
    st = dict(here.fresh(), mode="local", want="z8", want_at=1.0)
    st, a = sw.step(st, 3000.0, BOOM, BOOM)
    assert a == ("z8", "click") and st["want"] == "z8", "the actor clears want when it has switched"
    st = dict(here.fresh(), mode="z8", want="z8")
    st, a = sw.step(st, 3000.0, UP, BOOM)
    assert a is None and st["want"] is None
    st = dict(here.fresh(), mode="z8", want="local")
    st, a = sw.step(st, 3000.0, BOOM, BOOM)
    assert a == ("local", "click"), "the CLI's or the page's word to go local is acted on at once"


def test_without_a_mode_yet_the_machine_idles():
    sw = here.Switcher()
    st, a = sw.step(here.fresh(), 10.0, BOOM, BOOM)
    assert a is None and st["mode"] is None


# ── the watch loop: fake clock, fake probes, fake actor ───────────────────────────
class Loop:
    def __init__(self, path, mode, local=DOWN, z8=DOWN, rc=0):
        self.path, self.local, self.z8, self.rc, self.acts, self.now = path, local, z8, rc, [], 1000.0
        here.write_state(path, dict(here.fresh(), mode=mode, since=900.0))

    def act(self, to, reason, st):   # what afos-here.sh does: switch, then write the state
        self.acts.append((to, reason, self.now))
        if self.rc == 0:
            here.write_state(self.path, dict(here.read_state(self.path), mode=to, since=self.now, reason=reason, want=None, error=None))
        return self.rc

    def sleep(self, s):
        self.now += s

    def run(self, steps):
        here.watch(self.path, lambda: self.local(), lambda: self.z8(), self.act, clock=lambda: self.now, sleep=self.sleep,
                   tick=5.0, grace=60.0, steps=steps, log=lambda *a: None)


def test_the_loop_falls_back_after_the_grace_and_writes_what_it_saw_first(tmp_path):
    lp = Loop(str(tmp_path / "here.json"), "z8")
    lp.run(steps=14)   # 13 silent ticks of 5 s cover 60 s; the 14th acts
    assert lp.acts == [("local", "auto", 1060.0)], lp.acts
    st = here.read_state(lp.path)
    assert st["mode"] == "local" and st["reason"] == "auto" and st["lost_since"] == 1000.0, "the silence's start is kept for the page"


def test_the_loop_acts_on_a_click_and_records_a_failed_switch(tmp_path):
    lp = Loop(str(tmp_path / "here.json"), "local", z8=UP, rc=1)
    here.request(lp.path, "z8")
    lp.run(steps=1)
    assert lp.acts == [("z8", "click", 1000.0)]
    st = here.read_state(lp.path)
    assert st["mode"] == "local" and st["want"] is None and "could not switch to z8" in st["error"], "a failed click is said once, not retried forever"
    lp.rc = 0
    here.request(lp.path, "z8")
    lp.run(steps=1)
    assert here.read_state(lp.path)["mode"] == "z8" and here.read_state(lp.path)["error"] is None


def test_the_loop_writes_only_what_changed(tmp_path):
    lp = Loop(str(tmp_path / "here.json"), "z8", local=UP)
    p = tmp_path / "here.json"
    lp.run(steps=1)
    m1 = p.stat().st_mtime_ns
    lp.run(steps=3)
    assert p.stat().st_mtime_ns == m1, "the Z8 keeps answering: nothing to write every 5 s"


def test_the_view_is_the_pages_word():
    v = here.view(dict(here.fresh(), mode="local", since=5.0, reason="auto", lost_since=3.0, z8_up=True), "wsl", True)
    assert v == {"machine": "wsl", "switch": True, "mode": "local", "since": 5.0, "reason": "auto", "lost_since": 3.0, "z8_up": True, "want": None, "error": None}
    assert here.view(here.fresh(), "z8", False)["mode"] is None


def test_the_probes_read_json_and_turn_every_failure_into_none(tmp_path):
    hp = here.http_probe("http://127.0.0.1:9/api/here", timeout=0.5)   # port 9 (discard): nothing answers
    assert hp() is None
    import http.server   # a server from before this route: 404 is an answer (the Z8 is there), not silence

    class Old(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(404)
            self.end_headers()
            self.wfile.write(b'{"error": "not found"}')

        def log_message(self, *a):
            pass
    srv = http.server.HTTPServer(("127.0.0.1", 0), Old)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        assert here.http_probe(f"http://127.0.0.1:{srv.server_address[1]}/api/here", timeout=2)() == {}, "answered, no machine known"
    finally:
        srv.shutdown()
    assert "http.client" in here.Z8_PROBE_CMD and "r.status==200" in here.Z8_PROBE_CMD, "the ssh-side one-liner tolerates a 404 the same way"
    fake = tmp_path / "ssh"
    fake.write_text("#!/usr/bin/env bash\n[[ -n \"$DOWN\" ]] && exit 255\necho '{\"machine\": \"z8\"}'\n")
    fake.chmod(0o755)
    sp = here.ssh_probe(str(fake), "z8", "true", timeout=5)
    assert sp() == {"machine": "z8"}
    os.environ["DOWN"] = "1"
    try:
        assert sp() is None
    finally:
        del os.environ["DOWN"]
    assert here.ssh_probe(str(tmp_path / "missing"), "z8", "true")() is None


# ── the server ────────────────────────────────────────────────────────────────────
def _exe(p, text):
    p.write_text(text)
    p.chmod(0o755)
    return p


@pytest.fixture
def shells(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE", "AFD_URL", "AFD_TOKEN"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", FS_STUB)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\n")
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n")
    (tmp_path / "c").mkdir()
    out = {}
    for name, here_file in (("pc", str(tmp_path / "here.json")), ("z8", "")):
        cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / ("state-" + name)), port=0, brain="fleet",
                            fleet_session=str(fs), remote_session=str(fs), here_file=here_file)
        httpd = server.make_server(cfg)
        app = httpd.RequestHandlerClass.app
        monkeypatch.setattr(app, "session_record", lambda pid: {"status": "idle", "sessionId": "s"}, raising=False)
        monkeypatch.setattr(app, "transcript_for", lambda pid: None)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        out[name] = {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "app": app, "httpd": httpd, "here": here_file}
    yield out
    for s in out.values():
        s["httpd"].shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"}, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def test_get_api_here_names_this_machine_and_the_switch_state(shells):
    pc = shells["pc"]
    v = _get(pc["base"] + "/api/here")
    assert v["switch"] is False and v["mode"] is None and v["machine"], "a PC that never ran afos-here.sh has no switch yet (no file)"
    assert _post(pc["base"] + "/api/here", {"to": "z8"})[0] == 409, "… and no click to record"
    here.write_state(pc["here"], dict(here.fresh(), mode="local", since=1.0, reason="auto", lost_since=0.5, z8_up=False))
    v = _get(pc["base"] + "/api/here")
    assert v["switch"] is True and v["mode"] == "local" and v["reason"] == "auto" and v["z8_up"] is False and v["lost_since"] == 0.5
    assert _get(pc["base"] + "/api/fleet-state")["here"]["mode"] == "local", "the page's 5-s poll carries it (night-ui.js loadFS)"


def test_post_api_here_is_the_one_click_back_to_the_z8(shells):
    pc = shells["pc"]
    here.write_state(pc["here"], dict(here.fresh(), mode="local", since=1.0, z8_up=True))
    code, r = _post(pc["base"] + "/api/here", {"to": "z8"})
    assert (code, r) == (200, {"ok": True, "want": "z8"})
    assert here.read_state(pc["here"])["want"] == "z8", "the watcher acts on it within one tick"
    code, r = _post(pc["base"] + "/api/here", {"to": "nuc"})
    assert code == 400 and "z8" in r["error"]
    code, r = _post(pc["base"] + "/api/here", [])
    assert code == 400


def test_an_afos_without_a_here_file_has_no_switch(shells):
    z8 = shells["z8"]
    v = _get(z8["base"] + "/api/here")
    assert v["switch"] is False and v["mode"] is None and v["machine"]
    code, r = _post(z8["base"] + "/api/here", {"to": "local"})
    assert code == 409 and "switch" in r["error"]
    assert _get(z8["base"] + "/api/fleet-state")["here"]["switch"] is False


def test_the_machine_in_the_answer_is_machines_this_when_known(shells):
    pc = shells["pc"]
    pc["app"].machines.this = "wsl"
    assert _get(pc["base"] + "/api/here")["machine"] == "wsl"
    pc["app"].machines.this = None
    m = _get(pc["base"] + "/api/here")["machine"]
    assert m and m != "wsl", "without a machines.json the host name stands in, so the Z8 and the PC still differ"


def test_api_here_never_beats_the_ask_heartbeat(shells):
    pc = shells["pc"]
    beats = []
    pc["app"].asks.beat = lambda: beats.append(1)
    pc["app"].cfg.host_actions = True
    try:
        _get(pc["base"] + "/api/here")
        assert beats == [], "the watcher's probe every 5 s must not look like a page watching (CFG-1395 holds would follow)"
        _get(pc["base"] + "/api/fleet-state")
        assert beats == [1], "the page's own poll beats as before"
    finally:
        pc["app"].cfg.host_actions = False


def test_config_from_args_reads_the_here_file(tmp_path, monkeypatch):
    monkeypatch.setenv("AOS_PLATFORM", "linux")
    cfg = server.config_from_args(["--port", "8432", "--state-dir", str(tmp_path / "s"), "--here-file", str(tmp_path / "h.json")])
    assert cfg.here_file == str(tmp_path / "h.json")
    monkeypatch.setenv("AOS_HERE_FILE", str(tmp_path / "e.json"))
    assert server.config_from_args(["--port", "8432", "--state-dir", str(tmp_path / "s")]).here_file == str(tmp_path / "e.json")
    monkeypatch.delenv("AOS_HERE_FILE")
    cfg = server.config_from_args(["--port", "8432", "--state-dir", str(tmp_path / "s")])
    assert cfg.here_file == "", "a test copy reads no here file unless given one"
    assert server.here_file_for(server.Config(fleet_root="f", home="/h", state_dir="s", host_actions=True)) == "/h/.local/state/afos/here.json"
    assert server.here_file_for(server.Config(fleet_root="f", home="/h", state_dir="s", host_actions=False)) == ""
    assert server.here_file_for(server.Config(fleet_root="f", home="/h", state_dir="s", host_actions=True, here_file="/x")) == "/x"
