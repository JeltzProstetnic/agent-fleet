"""CFG-1329 (UN-130, the DEV 2026-12-06: "afos <the coordinator> shows a question mark but no question … user should not be expected to click
through tabs to find open questions, they should be presented to him no matter in which session he is, clearly indicated in
a title box or line which project the question is about") on the server: GET /api/fleet-state carries `questions`, every
waiting question across the live sessions, the one waited on longest first, each with its project, its kind and the card's
content — and the "?" flag per session is derived from that same list, so a "?" always has a card behind it.

Sessions here: two with an open AskUserQuestion asked at different times, a confidential one that waits, one whose record
says waiting with a permission dialog on its screen (the stub's dialog file), one whose record says waiting with nothing
readable (console-only). No real session, screen or file of the user's is touched: the driver is a stub, the transcripts temp files."""
import json
import random
import urllib.request

import pytest

import server
from aos import art, overlay
from test_dialog_round import write_round
from test_night_server import _exe
from test_pstate import hook, reply, user, write

STUB = """#!/usr/bin/env bash
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  [0-9]*) case "$2" in
       dialog) [ -f "$STUB/dialog-$1.txt" ] || { echo "remote-session: pid $1 shows no dialog" >&2; exit 1; }
               cat "$STUB/dialog-$1.txt" ;;
       *) echo ok ;;
     esac ;;
  *) exit 2 ;;
esac
"""
SESSIONS = {"cfg-agent-fleet": (11, "idle"), "waity": (14, "busy"), "waity2": (15, "busy"), "secret": (31, "busy"),
            "permy": (41, "waiting"), "stuck": (51, "waiting"), "notes": (21, "busy")}
PERM_DIALOG = ("pid 41 shows Bash command — 3 options\n  1. Yes\n  2. Yes, and don't ask again for rm commands in this session\n"
               "  3. No, and tell Claude what to do differently (esc)\nanswer with: remote-session.sh 41 answer-dialog d41 <n>\n")


def ask_round(path, qid, ts, text="ship it?"):
    write_round(path, ask={"id": qid, "questions": [{"question": f"{qid}: {text}", "header": "Ship", "multiSelect": False,
                                                       "options": [{"label": "Yes", "description": "now"}, {"label": "No", "description": "later"}]}]},
                before=[hook("Coordinator"), reply("**Coordinator** — one question.")])
    lines = path.read_text().splitlines()
    ev = json.loads(lines[-1])
    ev["timestamp"] = ts
    lines[-1] = json.dumps(ev)
    path.write_text("\n".join(lines) + "\n")


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    monkeypatch.setattr(server, "DIALOG_TTL", 0)   # every poll reads the transcripts again: an answer shows on the next poll
    fs = _exe(tmp_path / "fs.sh", STUB)
    (tmp_path / "list.txt").write_text("".join(f"{n}: {st}, pid {pid}, context 30 %\n" for n, (pid, st) in SESSIONS.items()))
    (tmp_path / "dialog-41.txt").write_text(PERM_DIALOG)
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (fleet / "setup" / "config" / "fleet-session-confidential.conf").write_text("confidential_root=~/secret\n")
    rows = "".join(f"| {n} | P1 | — | `~/{n}` | x | w | code | active | n |\n" for n in SESSIONS)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    for n in SESSIONS:
        (tmp_path / n).mkdir()
    trs = {pid: tmp_path / f"{n}.jsonl" for n, (pid, _) in SESSIONS.items()}
    for n, (pid, _) in SESSIONS.items():
        write(trs[pid], hook("Coordinator"), user("go"), reply("**Coordinator** — on it."))
    ask_round(trs[14], "toolu_waity", "2026-12-04T21:00:00.000Z")
    ask_round(trs[15], "toolu_waity2", "2026-12-04T20:00:00.000Z")   # waited on longest
    ask_round(trs[31], "toolu_secret", "2026-12-04T22:00:00.000Z", text="the private thing?")   # the confidential family: shown on the user's screen since CFG-1339
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": next(st for n, (p, st) in SESSIONS.items() if p == pid), "sessionId": f"s-{pid}"}
    app.transcript_for = lambda pid: str(trs[pid]) if pid in trs else None
    import threading
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "app": app, "trs": trs}
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def test_every_waiting_question_is_listed_oldest_first_with_project_and_kind(desk):
    fs = _get(desk["base"] + "/api/fleet-state")
    qs = fs["questions"]
    print(json.dumps([{k: v for k, v in q.items() if k != "dialog"} for q in qs], indent=1))
    assert [q["project"] for q in qs[:3]] == ["waity2", "waity", "secret"], "the question waited on longest comes first"
    assert {q["project"] for q in qs[3:]} == {"permy", "stuck"}, "no time in a transcript: after the timed ones, from when first listed"
    by = {q["project"]: q for q in qs}
    # every kind the own-tab card handles: the round from the transcript (no hook holds it here, so it is Claude Code's own picker
    # in the console — shown read-only, CFG-1503), a screen dialog, console-only — and the confidential family's round like any
    # other (CFG-1339; before: {"kind": "confidential"} and nothing of it)
    assert by["waity2"]["kind"] == "ask-console" and by["waity2"]["dialog"]["id"] == "toolu_waity2"
    assert by["waity2"]["dialog"]["questions"][0]["question"] == "toolu_waity2: ship it?"
    assert by["permy"]["kind"] == "approval" and [o["text"] for o in by["permy"]["dialog"]["options"]][0] == "Yes"
    assert by["stuck"]["kind"] == "console-only"
    assert by["secret"]["kind"] == "ask-console" and by["secret"]["dialog"]["id"] == "toolu_secret"
    assert "the private thing?" in json.dumps(by["secret"]), "the family's question is on the user's screen, in every tab"
    # when each was asked: the transcript's time for a round, None-free ordering keys so the page can sort the same way
    assert by["waity2"]["since"] < by["waity"]["since"] and all(isinstance(q["since"], (int, float)) for q in qs), qs
    # the title's colour: the project's own hue, the one its tile's gradient starts with (art.icon_svg's first draw)
    seed = desk["app"].seeds.get("project:waity2")
    assert by["waity2"]["hue"] == random.Random(seed).randrange(360) == art.icon_hue("waity2", seed, "code project:waity2")
    # an installation's own glyph (its overlay's "glyph_svgs": a company logo in fixed brand colours) has no hue of its own:
    # the accent, then (the owner's: tests/test_owner_questions.py)
    assert art.icon_hue("acme", 1, "code project:acme") is not None, "no overlay: an ordinary project tile"
    overlay.use({"project_glyphs": {"acme": "acme-logo"}, "glyph_svgs": {"acme-logo": lambda label: "<svg/>"}})
    assert art.icon_hue("acme", 1, "code project:acme") is None, "the installation's logo has no hue of its own"
    assert art.icon_hue("waity2", seed, "code project:waity2") == by["waity2"]["hue"], "every other project keeps its hue"


def test_the_question_flag_and_the_card_list_are_one_source(desk):
    fs = _get(desk["base"] + "/api/fleet-state")
    flagged = {n for n, s in fs["sessions"].items() if s["question"]}
    listed = {q["project"] for q in fs["questions"]}
    print("flagged:", sorted(flagged), "listed:", sorted(listed))
    assert flagged == listed == {"waity2", "waity", "secret", "permy", "stuck"}, "a ? on a tab or tile always has a card behind it"
    assert fs["sessions"]["cfg-agent-fleet"]["question"] is False and fs["sessions"]["notes"]["question"] is False
    # the persona dots (CFG-1289) come from the same flag: the Coordinator's "question" dots are exactly the listed projects
    dots = {d["project"] for d in fs["personas"]["persona:coordinator"]["dots"] if d["state"] == "question"}
    assert dots == listed, dots


def test_an_answered_round_leaves_the_list_and_its_flag_on_the_next_poll(desk):
    assert "waity2" in {q["project"] for q in _get(desk["base"] + "/api/fleet-state")["questions"]}
    tr = desk["trs"][15]
    with open(tr, "a") as fh:   # answered in its console (or from any tab's card): the tool_result lands in the transcript
        fh.write(json.dumps({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "toolu_waity2", "content": "Yes"}]}}) + "\n")
    desk["app"]._cache.pop("sessions", None)
    fs = _get(desk["base"] + "/api/fleet-state")
    print([q["project"] for q in fs["questions"]])
    assert "waity2" not in {q["project"] for q in fs["questions"]} and fs["sessions"]["waity2"]["question"] is False
    assert fs["questions"][0]["project"] == "waity", "the next-oldest moves up"
