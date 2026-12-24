"""CFG-1259 (UN-111) and CFG-1269 (UN-118) on the server: GET /api/fleet-state reads care, loop, DND, AFK, the context
sidecars, the cswap weekly window, GPI and the GPU leases from a TEMP HOME; POST /api/night and POST /api/session/<p>/loop
type the fleet's whole-message quick commands into the Coordinator session (or that session) through the path the chat
already uses — a stub fleet-session.sh here, which logs every line it gets — and AFK through a stub afd CLI.

Nothing here reaches a real session, the user's real ~/.afd-* files, or the real AFD: every path points at tmp_path, the
leases come from a fixture HTTP server named in the temp HOME's .afd-env. The owner overlay's remote GPU machine (the Z8's
cards) is tests/test_owner_night.py."""
import http.server
import json
import stat
import threading
import time
import urllib.error
import urllib.request

import pytest

import server

FS_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "the old reply" ;;
  send) n=$(grep -c '^send' "$STUB/calls.log")
        if [ -f "$STUB/send.rc.$n" ]; then cat "$STUB/send.err" >&2; exit "$(cat "$STUB/send.rc.$n")"; fi
        echo "sent to $2" ;;
  [0-9]*) case "$2" in
       dialog) [ -f "$STUB/dialog-$1.txt" ] || { echo "remote-session: pid $1 shows no dialog" >&2; exit 1; }
               cat "$STUB/dialog-$1.txt" ;;
       *) echo ok ;;
     esac ;;
  *) exit 2 ;;
esac
"""
AFD_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$*" >> "$STUB/afd.log"
echo "AFK mode $2"
"""
DIALOG_REFUSAL = ("fleet-session: refused: pid 11 shows a dialog (an unanswered AskUserQuestion in its transcript), "
                  "whose selector acts on single keys — nothing typed")
PROFILE = "# User Profile — Anna Muster\n\n**Anna Muster** — R&D AI Transformation Manager\n"
HANDOVER = "# Handover\n\n## Parked decisions\n- Q-ALPHA-1: which voice for the gap? Voice A (recommended), Voice B\n- Q-ALPHA-2: re-run pass 2?\n\n## Next\n"


def _exe(path, text):
    path.write_text(text)
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    return path


def calls(tmp, verb="send"):
    p = tmp / "calls.log"
    rows = [l.rstrip("\x1f").split("\x1f") for l in p.read_text().splitlines()] if p.exists() else []
    return [r for r in rows if r[0] == verb]


@pytest.fixture
def night(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs, afd = _exe(tmp_path / "fs.sh", FS_STUB), _exe(tmp_path / "afd", AFD_STUB)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\nalpha: busy, pid 21, context 55 %\n"
                                       "secret: idle, pid 31, context 12 %\n")
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "global" / "foundation").mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text(PROFILE)
    (fleet / "setup" / "config" / "fleet-session-confidential.conf").write_text("confidential_root=~/secret\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| alpha | P1 | — | `~/alpha` | x | w | code | active | n |\n| secret | P2 | — | `~/secret` | x | w | code | active | n |\n")
    for d in ("c", "alpha/docs", "secret/docs"):
        (tmp_path / d).mkdir(parents=True)
    (tmp_path / "alpha" / "docs" / "pending-voices.md").write_text(HANDOVER)
    (tmp_path / "secret" / "docs" / "pending-x.md").write_text("## Parked decisions\n- Q-SEC-1: a private question\n")
    records = {11: {"status": "idle", "sessionId": "s-coord"}, 21: {"status": "busy", "sessionId": "s-alpha"}, 31: {"status": "idle", "sessionId": "s-sec"}}
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs), afd_cli=str(afd))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "session_record", lambda pid: records.get(pid), raising=False)   # never the host's /proc
    monkeypatch.setattr(app, "transcript_for", lambda pid: None)
    monkeypatch.setattr(app, "spawn", lambda f: f())   # the Coordinator's lines one after the other, in this thread
    slept = []
    monkeypatch.setattr(app, "sleep", lambda s: slept.append(s), raising=False)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "app": app, "records": records, "slept": slept}
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def _state(tmp):
    """The temp HOME as the user's machine has it tonight: DND and AFK on, care active over alpha, alpha looping, sidecars,
    cswap's weekly window, a GPI job beside a service."""
    (tmp / ".afd-dnd").write_text("2026-12-04T01:22:00.000Z\n")
    (tmp / ".afd-afk").write_text("2026-12-04T01:22:01.000Z\n")
    (tmp / ".afd-care").write_text("active 1796342621 11 cfg-agent-fleet s-coord 80 alpha\n")
    (tmp / ".afd-loop.d").mkdir()
    (tmp / ".afd-loop.d" / "21").write_text(f"state=active\npid=21\nproject=alpha\ncwd={tmp / 'alpha'}\nmax=5\nrestarts=1\nround=2\nuntil=-\nitems=-\n")
    (tmp / ".claude").mkdir()
    (tmp / ".claude" / ".context-budget-s-alpha.json").write_text(json.dumps({"pct": 63, "remaining": 37, "size": 1000000, "used_k": 630}))
    (tmp / ".claude" / ".context-budget-s-coord.json").write_text(json.dumps({"pct": 41, "remaining": 59, "size": 1000000, "used_k": 410}))
    (tmp / ".claude" / ".gpi-state.json").write_text(json.dumps({"ops": {
        "aos-shell": {"label": "aos-shell prototype :8431", "kind": "service", "started": 1},
        "voice": {"label": "Voice batch alpha", "pct": 5, "detail": "IndexTTS-2", "started": 2}}, "updated": 3}))
    st = tmp / ".local" / "state" / "cswap-fleet"
    st.mkdir(parents=True)
    (st / "status.json").write_text(json.dumps({"accounts": [{"number": 1, "email": "mg@example.org", "alias": "ultra", "active": True,
        "usage": {"sevenDay": {"pct": 90.0, "clock": "Dec 8 21:59", "countdown": "4d 18h", "expectedPct": 32.0, "aheadOfPace": True}}}]}))


# ---- reading: everything from the temp HOME ----
def test_fleet_state_reads_care_loop_dnd_afk_usage_and_tasks_from_home(night):
    _state(night["tmp"])
    s = _get(night["base"] + "/api/fleet-state")
    print(json.dumps({k: s[k] for k in ("user", "dnd", "afk", "care", "night", "usage", "tasks")}, indent=1))
    print(json.dumps(s["sessions"], indent=1))
    assert s["user"] == {"name": "Anna", "from": "profile"}
    assert s["dnd"]["on"] and s["afk"]["on"] and s["night"] is True
    assert s["care"]["state"] == "active" and s["care"]["scope"] == ["alpha"] and s["care"]["threshold"] == 80
    p = s["sessions"]["alpha"]
    assert p["care"] is True and s["sessions"]["cfg-agent-fleet"]["care"] is False, "the caretaker is not under its own care"
    assert p["loop"]["on"] is True and p["loop"]["left"] == "round 2 · 4 restart(s) left of 5", p["loop"]
    assert p["ctx"] == {"pct": 63, "band": "orange", "used_k": 630, "size": 1000000}
    assert s["sessions"]["cfg-agent-fleet"]["ctx"]["band"] == "green"
    assert [(d["id"], d["text"]) for d in p["parked"]] == [("Q-ALPHA-1", "which voice for the gap? Voice A (recommended), Voice B"),
                                                          ("Q-ALPHA-2", "re-run pass 2?")]
    assert s["usage"] == {"alias": "ultra", "active": True, "plan": None, "pct": 90, "clock": "Dec 8 21:59", "countdown": "4d 18h",
                          "expected": 32, "ahead": True, "five": None}   # CFG-1291: no 5-hour window on this account
    assert "mg@example.org" not in json.dumps(s)
    assert [t["label"] for t in s["tasks"] if t["kind"] == "job"] == ["Voice batch alpha"], "a service is not a job (CFG-1100)"


def test_a_confidential_sessions_parked_decisions_are_shown_like_any_others(night):
    """CFG-1339 (the DEV: "i should be able to see <a confidential project> just like other <work> sessions"): the family's
    parked decisions carry their id and words on the user's screen (before: {"id": None, "text": None}, a count only)."""
    s = _get(night["base"] + "/api/fleet-state")
    sec = s["sessions"]["secret"]
    print(sec, [x for x in s["parked"] if x["project"] == "secret"])
    assert len(sec["parked"]) == 1 and sec["parked"][0]["id"] == "Q-SEC-1" and "private question" in sec["parked"][0]["text"], sec["parked"]
    assert any(d["project"] == "secret" and d["id"] == "Q-SEC-1" for d in s["parked"])
    assert s["parked_total"] == 3


def test_an_answered_parked_decision_leaves_the_count(night):
    """CFG-1430: the record parked-answer-record.sh leaves for an answered parked decision takes it off the badge and
    the moon's list, while the handover still lists it."""
    d = night["tmp"] / ".afd-loop.d" / "parked-answered"
    d.mkdir(parents=True)
    (d / "Q-ALPHA-2").write_text("1796342621 alpha\nyes\n")
    s = _get(night["base"] + "/api/fleet-state")
    print(s["sessions"]["alpha"]["parked"], s["parked"])
    assert [x["id"] for x in s["sessions"]["alpha"]["parked"]] == ["Q-ALPHA-1"]
    assert s["parked_total"] == 2 and all(x["id"] != "Q-ALPHA-2" for x in s["parked"])


def test_nothing_on_reads_as_nothing_on(night):
    s = _get(night["base"] + "/api/fleet-state")
    assert not s["dnd"]["on"] and not s["afk"]["on"] and s["care"] is None and s["night"] is False and s["usage"] is None
    assert s["sessions"]["alpha"]["loop"] is None and s["sessions"]["alpha"]["ctx"] == {"pct": 55, "band": "yellow", "used_k": None, "size": None}


def afd_fixture(seen):
    """A fixture AFD: every GET logged into seen as (path, Authorization), each answered with one lease on the card."""
    class AFD(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_GET(self):
            seen.append((self.path, self.headers.get("Authorization")))
            body = json.dumps({"capacity": 18420, "used": 8700, "free": 9720, "unit": "MiB", "server_now": 1_796_341_200_000,
                               "active": [{"project": "alpha", "job": "voice-batch", "amount": 8700, "granted_at": 1_796_340_000_000}],
                               "queue": []}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(body)

    afd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), AFD)
    threading.Thread(target=afd.serve_forever, daemon=True).start()
    return afd


def fleet_state_with_afd(night):
    """GET /api/fleet-state with the temp HOME's .afd-env naming a fixture AFD → (the AFD's log, the state)."""
    seen = []
    afd = afd_fixture(seen)
    (night["tmp"] / ".afd-env").write_text(f"AFD_URL=http://127.0.0.1:{afd.server_address[1]}\nAFD_TOKEN=fixture-token\n")
    try:
        s = _get(night["base"] + "/api/fleet-state")
    finally:
        afd.shutdown()
    print(seen, s["tasks"])
    return seen, s


def test_gpu_leases_come_from_the_afd_named_in_homes_afd_env(night):
    seen, s = fleet_state_with_afd(night)
    # every lease read goes to the AFD in HOME's .afd-env with its token: this PC's card, and (CFG-1314) no other machine's
    # cards where the installation names none
    assert seen == [("/api/resources/gpu%3Awsl-4090", "Bearer fixture-token")], seen
    assert [t for t in s["tasks"] if t["kind"] == "lease"] == [   # each job names its card (CFG-1679)
        {"kind": "lease", "project": "alpha", "job": "voice-batch", "amount": 8700, "unit": "MiB", "minutes": 20, "queued": None,
         "resource": "gpu:wsl-4090"}]
    assert "fixture-token" not in json.dumps(s)


# ---- the moon: good night in one click, the lines one after the other into the Coordinator ----
def test_the_moon_types_dnd_then_care_into_the_coordinator(night):
    code, r = _post(night["base"] + "/api/night", {"op": "on"})
    sent = calls(night["tmp"])
    print(code, r, sent)
    assert code == 200 and r["ok"] and r["lines"] == ["dnd", "care"]
    assert [(c[1], c[2]) for c in sent] == [("cfg-agent-fleet", "dnd"), ("cfg-agent-fleet", "care")]
    assert all(c[3] == "--ordered" and "aos-shell" in c[4] for c in sent), "the user's click is the order the typing gate logs"
    job = _get(night["base"] + "/api/fleet-state")["sending"]
    assert job["done"] and [(x["line"], x["state"]) for x in job["lines"]] == [("dnd", "sent"), ("care", "sent")]
    assert not calls(night["tmp"], "afd")


def test_good_morning_switches_them_off(night):
    code, r = _post(night["base"] + "/api/night", {"op": "off"})
    assert code == 200 and [c[2] for c in calls(night["tmp"])] == ["dnd off", "care off"]


def test_the_next_line_waits_until_the_coordinator_is_idle(night):
    recs, slept = night["records"], night["slept"]
    recs[11] = {"status": "busy", "sessionId": "s-coord"}
    polls = []

    def sleep(s):
        polls.append(s)
        if len(polls) == 4:   # the Coordinator finishes its turn after a few polls
            recs[11] = {"status": "idle", "sessionId": "s-coord"}
    night["app"].sleep = sleep
    code, r = _post(night["base"] + "/api/night", {"op": "on"})
    print(polls, calls(night["tmp"]))
    assert code == 200 and [c[2] for c in calls(night["tmp"])] == ["dnd", "care"]
    assert len(polls) >= 4, "no line was typed while the Coordinator was busy"


def test_a_coordinator_with_only_a_background_shell_is_idle_and_gets_its_line_at_once(night):
    """CFG-1736: status "shell" (the turn over, a background shell / Monitor / agent running) takes a typed line — no wait."""
    night["records"][11] = {"status": "shell", "sessionId": "s-coord"}
    polls = []
    night["app"].sleep = polls.append
    code, r = _post(night["base"] + "/api/night", {"op": "on"})
    # only the fixed settle pause after a line (NIGHT_SETTLE), never the idle wait's poll (NIGHT_POLL)
    assert code == 200 and [c[2] for c in calls(night["tmp"])] == ["dnd", "care"] and server.NIGHT_POLL not in polls, polls


def test_a_refused_line_stops_the_rest_and_says_why(night):
    (night["tmp"] / "send.rc.1").write_text("3")
    (night["tmp"] / "send.err").write_text(DIALOG_REFUSAL + "\n")
    code, r = _post(night["base"] + "/api/night", {"op": "on"})
    job = _get(night["base"] + "/api/fleet-state")["sending"]
    print(job)
    assert code == 200 and [c[2] for c in calls(night["tmp"])] == ["dnd"], "care is not typed after a refused dnd"
    assert [(x["line"], x["state"]) for x in job["lines"]] == [("dnd", "failed"), ("care", "skipped")]
    assert job["lines"][0]["why"] == "dialog" and job["done"]


def test_single_switches_type_one_line_each(night):
    for body, line in (({"op": "dnd", "on": True}, "dnd"), ({"op": "dnd", "on": False}, "dnd off"),
                       ({"op": "care", "on": True}, "care"), ({"op": "care", "on": True, "projects": ["alpha"], "threshold": 85}, "care alpha 85"),
                       ({"op": "care", "on": False}, "care off")):
        before = len(calls(night["tmp"]))
        code, r = _post(night["base"] + "/api/night", body)
        got = [c[2] for c in calls(night["tmp"])][before:]
        print(body, code, got)
        assert code == 200 and got == [line], f"{body}: typed {got}"


def test_a_bad_care_scope_or_limit_types_nothing(night):
    for body in ({"op": "care", "on": True, "projects": ["nobody-runs-this"]}, {"op": "care", "on": True, "threshold": 95},
                 {"op": "care", "on": True, "projects": "alpha"}, {"op": "bogus"}):
        code, r = _post(night["base"] + "/api/night", body)
        assert code == 400 and not r["ok"] and r["error"], f"{body}: {code} {r}"
    assert calls(night["tmp"]) == []


def test_afk_alone_goes_through_the_afd_cli(night):
    code, r = _post(night["base"] + "/api/night", {"op": "afk", "on": True})
    code2, r2 = _post(night["base"] + "/api/night", {"op": "afk", "on": False})
    log = (night["tmp"] / "afd.log").read_text().splitlines()
    print(log, r, r2)
    assert code == code2 == 200 and r["ok"] and r2["ok"] and log == ["afk on", "afk off"]
    assert calls(night["tmp"]) == [], "AFK alone types nothing into the Coordinator"


def test_no_coordinator_no_lines(night):
    (night["tmp"] / "list.txt").write_text("alpha: busy, pid 21, context 55 %\n")
    code, r = _post(night["base"] + "/api/night", {"op": "on"})
    print(code, r)
    assert code == 409 and "not running" in r["error"] and "af cfg-agent-fleet" in r["error"] and calls(night["tmp"]) == []


# ---- a session tab's ↻▾: loop lines into THAT session ----
def test_the_loop_control_types_into_that_session(night):
    for body, line in (({"mode": "on"}, "loop"), ({"mode": "count", "n": 3}, "loop 3"), ({"mode": "until", "at": "06:00"}, "loop 06:00"),
                       ({"mode": "items", "items": ["CFG-1259"]}, "loop CFG-1259"), ({"mode": "off"}, "loop off")):
        before = len(calls(night["tmp"]))
        code, r = _post(night["base"] + "/api/session/alpha/loop", body)
        got = [(c[1], c[2]) for c in calls(night["tmp"])][before:]
        assert code == 200 and r["ok"] and r["sent"] == line and got == [("alpha", line)], f"{body}: {code} {r} {got}"
    code, r = _post(night["base"] + "/api/session/alpha/loop", {"mode": "count", "n": 0})
    assert code == 400 and not r["ok"]
    (night["tmp"] / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\n")
    night["app"]._cache.pop("sessions", None)
    n = len(calls(night["tmp"]))
    code, r = _post(night["base"] + "/api/session/alpha/loop", {"mode": "on"})
    assert code == 409 and "not running" in r["error"] and len(calls(night["tmp"])) == n


def test_the_loop_control_at_a_question_says_so(night):
    (night["tmp"] / "send.rc.1").write_text("3")
    (night["tmp"] / "send.err").write_text(DIALOG_REFUSAL.replace("pid 11", "pid 21") + "\n")
    code, r = _post(night["base"] + "/api/session/alpha/loop", {"mode": "on"})
    assert code == 200 and r["ok"] is False and r["why"] == "dialog"


# ---- a test copy switches nothing of the user's real night ----
def test_a_test_copy_refuses_every_control(night):
    night["app"].cfg.host_actions = False
    for path, body in (("/api/night", {"op": "on"}), ("/api/night", {"op": "afk", "on": True}), ("/api/session/alpha/loop", {"mode": "on"})):
        code, r = _post(night["base"] + path, body)
        assert r["ok"] is False and "test copy" in r["error"], f"{path}: {r}"
    assert calls(night["tmp"]) == [] and not (night["tmp"] / "afd.log").exists()


# ---- Q-AFOS-PARKED: a parked decision the session asks comes as the existing question card (UN-052) ----
QUESTION = ("pid {pid} shows an AskUserQuestion — 2 options, the cursor on 1:\n  1. Voice A (recommended)\n  2. Voice B\n"
            "  the question: Q-ALPHA-1: which voice for the gap?\n"
            "answer with: remote-session.sh {pid} answer <one number> | answer text \"<line>\" (x)\n")


def test_a_parked_decision_asked_after_dnd_shows_as_the_question_card(night, monkeypatch):
    t = night["tmp"] / "alpha.jsonl"
    t.write_text("\n".join(json.dumps(x) for x in [
        {"type": "user", "message": {"content": "DND_END: ask your parked decisions"}},
        {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "toolu_p1", "name": "AskUserQuestion",
                                                        "input": {"questions": [{"question": "Q-ALPHA-1: which voice for the gap?"}]}}]}}]) + "\n")
    monkeypatch.setattr(night["app"], "transcript_for", lambda pid: str(t) if pid == 21 else None)
    (night["tmp"] / "dialog-21.txt").write_text(QUESTION.format(pid=21))
    v = _get(night["base"] + "/api/session/alpha")
    print(v["live"], v["dialog"])
    assert v["live"]["status"] == "waiting" and v["dialog"]["question"] == "Q-ALPHA-1: which voice for the gap?"
    assert [o["text"] for o in v["dialog"]["options"]] == ["Voice A (recommended)", "Voice B"]
    # CFG-1503: read from the screen, it is Claude Code's own picker — shown read-only, a pick from here is refused, never typed
    assert v["dialog"]["kind"] == "ask-console"
    code, r = _post(night["base"] + "/api/session/alpha/answer", {"picks": [1]})
    assert code == 200 and r["ok"] is False and r["why"] == "console", r
    assert not any(c[1] == "answer" for c in calls(night["tmp"], "21")), calls(night["tmp"], "21")


def test_a_coordinator_waiting_only_for_a_workflow_gets_its_line_at_once_a_mid_turn_one_waits(night):
    """CFG-1752: the Coordinator's record says busy while a Workflow it started runs with its prompt handed back (the transcript's
    turn over but for the Workflow call, the driver's probe seeing the wait on its screen): no idle wait, the line goes at once.
    Mid-turn the wait polls as for any busy session — and the probe is not asked (the transcript is the first gate)."""
    from aos import turn
    from test_turn import LIB as TURN_LIB, MID_TOOL, WF_OPEN, write_rows
    tmp, app = night["tmp"], night["app"]
    probe = _exe(tmp / "probe.sh", '#!/usr/bin/env bash\necho "$*" >> "$STUB/probes"\ncat "$STUB/probe.word"\n')
    (tmp / "probe.word").write_text("workflow\n")
    app.turn_lib, app.turn_probe = turn.load_lib(str(TURN_LIB)), turn.TurnProbe(str(probe))
    tr = write_rows(tmp / "coord.jsonl", WF_OPEN)
    app.transcript_for = lambda pid: tr if pid == 11 else None
    night["records"][11] = {"status": "busy", "sessionId": "s-coord"}
    polls = []
    app.sleep = polls.append
    code, r = _post(night["base"] + "/api/night", {"op": "on"})
    assert code == 200 and [c[2] for c in calls(night["tmp"])] == ["dnd", "care"] and server.NIGHT_POLL not in polls, polls
    probes = (tmp / "probes").read_text().splitlines()
    assert probes and set(probes) == {"11 --probe"}, probes
    # mid-turn: the wait polls until the record says idle, as before; the probe is not asked again
    write_rows(tmp / "coord.jsonl", MID_TOOL)
    app._cache.pop("turn-11", None)
    polls.clear()

    def sleep(s):
        polls.append(s)
        if len(polls) == 3:
            night["records"][11] = {"status": "idle", "sessionId": "s-coord"}
    app.sleep = sleep
    code, r = _post(night["base"] + "/api/night", {"op": "dnd", "on": False})
    assert code == 200 and server.NIGHT_POLL in polls and [c[2] for c in calls(night["tmp"])][-1] == "dnd off", polls
    assert (tmp / "probes").read_text().splitlines() == probes, "mid-turn: the screen is not read"
