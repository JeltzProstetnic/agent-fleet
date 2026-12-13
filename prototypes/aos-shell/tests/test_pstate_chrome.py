"""CFG-1289 (UN-122) in a real headless Chrome, offline: a test server whose live sessions are the Coordinator's eight — two
waiting at an AskUserQuestion (asked at different times), one in AFD's GPU queue, the rest idle or busy — and the Companion's
one (her bold name opens the latest reply), the coder on LM Studio (not loaded here: a grey hollow brain dot). Measured by
tests/pstate.check.mjs: each face's dots (6 + "+N", most urgent first, the hover listing all) and its "?" (the longest-waited
question first, then the next), the badge (the dot where the team is visible, the logo with all personas' dots after a double
click, its "?" across all personas), Settings › Appearance and the onboarding step with the logo grid, "Upload your own" and
the place, the taskbar place. The screenshots the DEV asked for land in shots/ (gitignored). No real session or file of the
user's is touched. The transcripts carry the team's own names (the owner overlay's too: tests/test_owner_pstate_chrome.py)."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server
from test_dialog_round import hold_slot, write_round
from test_night_server import _exe
from test_pstate import STUB, hook, reply, user, write

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SESSIONS = {"cfg-agent-fleet": (11, "idle"), "waity": (14, "busy"), "waity2": (15, "busy"), "alpha": (21, "busy"), "s5": (25, "idle"),
            "s6": (26, "idle"), "s7": (27, "idle"), "s8": (28, "busy"), "life": (31, "busy")}


def ask_round(path, qid, ts, name="Coordinator", hold=False):
    """A one-question round in the transcript at `path`; `hold=True` (CFG-1503) also writes the session's hook slot under the
    test home (`path.parent`), so the card is the answerable one — an unheld question shows read-only (`ask-console`)."""
    ask = {"id": qid, "questions": [{"question": f"{qid}: ship it?", "header": "Ship", "multiSelect": False,
                                     "options": [{"label": "Yes", "description": "now"}, {"label": "No", "description": "later"}]}]}
    write_round(path, ask=ask, before=[hook(name), reply(f"**{name}** — one question.")])
    lines = path.read_text().splitlines()
    ev = json.loads(lines[-1])
    ev["timestamp"] = ts
    lines[-1] = json.dumps(ev)
    path.write_text("\n".join(lines) + "\n")
    if hold:
        hold_slot(path.parent, path.stem, ask)


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", STUB)
    (tmp_path / "list.txt").write_text("".join(f"{n}: {st}, pid {pid}, context 30 %\n" for n, (pid, st) in SESSIONS.items()))
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    rows = "".join(f"| {n} | P1 | — | `~/{n}` | x | w | code | active | n |\n" for n in SESSIONS)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n" + rows)
    for n in SESSIONS:
        (tmp_path / n).mkdir()
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    # the replies open with the team's own names: the public ones, or the overlay's where a test runs as the owner
    names = {t["key"]: t["name"] for t in app.team()}
    coord, companion = names["coordinator"], names["companion"]
    trs = {pid: tmp_path / f"{n}.jsonl" for n, (pid, _) in SESSIONS.items()}
    for n, (pid, _) in SESSIONS.items():
        write(trs[pid], hook(coord), user("go"), reply(f"**{coord}** — on it."))
    write(trs[31], hook(coord), user("long day"), reply(f"**{companion}** — rest a while."))
    ask_round(trs[14], "toolu_waity", "2026-12-04T21:00:00.000Z", coord, hold=True)
    ask_round(trs[15], "toolu_waity2", "2026-12-04T20:00:00.000Z", coord, hold=True)   # waited on longest
    app.session_record = lambda pid: {"status": next(st for n, (p, st) in SESSIONS.items() if p == pid), "sessionId": f"s-{pid}"}
    app.transcript_for = lambda pid: str(trs[pid]) if pid in trs else None
    app.lease_raw = lambda: {"capacity": 18420, "used": 18420, "free": 0, "unit": "MiB", "server_now": 1_796_341_200_000,   # s7 waits for the card
                             "active": [{"project": "alpha", "job": "talking-head", "amount": 18420, "granted_at": 1_796_340_000_000}],
                             "queue": [{"project": "s7", "job": "voice", "amount": 8700, "position": 1}]}
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "app": app}
    httpd.shutdown()


def run_check(desk):
    """tests/pstate.check.mjs against the desk → what it measured (its errors asserted empty)."""
    shots = os.path.join(os.path.dirname(HERE), "shots")
    r = subprocess.run(["node", os.path.join(HERE, "pstate.check.mjs"), desk["base"], shots], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:8000])
    assert out["errors"] == [], out["errors"]
    return out, shots


def test_each_personas_sessions_in_chrome(desk):
    assert desk["app"].brains.set("coder", "lmstudio") == (True, None)   # a brain of her own: LM Studio, not loaded here
    out, shots = run_check(desk)
    # the server's view: the Coordinator's eight sessions, the most urgent first (Q-1289-OVERFLOW)
    assert out["server"]["coordinator"][:3] == ["waity2:question", "waity:question", "s7:gpu"] and len(out["server"]["coordinator"]) == 8, out["server"]
    # the faces: 6 dots then +N, a "?" on the Coordinator only; the hover lists every session; a brain dot for the coder on
    # LM Studio (not loaded here: grey hollow)
    b = out["coordinator"]
    assert b["dots"] == ["question", "question", "gpu", "working", "working", "idle"] and b["more"] == "+2", b
    assert b["q"] and b["q"]["text"] == "?" and "2 questions" in b["q"]["title"] and "longest" in b["q"]["title"], b["q"]
    assert b["title"].count("\n") == 7 and b["title"].startswith("waity2 · waiting at a question · asked") and "s7 · waiting for the GPU" in b["title"], b["title"]
    assert out["companion"]["dots"] == ["working"] and out["companion"]["more"] is None and out["companion"]["q"] is None, out["companion"]
    assert out["designer"]["dots"] == [] and out["designer"]["q"] is None and out["designer"]["title"] == "no session"
    assert out["coder"]["dots"] == ["unloaded"] and out["coder"]["title"].startswith("LM Studio (this PC) · unloaded"), out["coder"]
    assert len(out["coder"]["hollow"]) == 1 and out["coder"]["hollow"][0] in ("rgba(0, 0, 0, 0)", "transparent"), out["coder"]["hollow"]
    assert out["local"] is None, "no local Coordinator in the public team"
    # the colours the DEV gave (Q-1289-COLOURS): working cyan pulsing, idle green, question amber, GPU blue blinking, unloaded
    # grey hollow (the coder's LM Studio dot; no face is "off" any more — Q-LOCAL-ON, CFG-1297)
    c = out["colours"]
    assert c["working"]["anim"] not in ("none", "") and c["gpu"]["anim"] not in ("none", "") and c["idle"]["anim"] in ("none", ""), c
    assert c["working"]["bg"] == "rgb(111, 195, 201)" and c["question"]["bg"] == "rgb(242, 184, 75)" and c["gpu"]["bg"] == "rgb(76, 194, 255)", c
    assert c["idle"]["bg"] == "rgb(63, 185, 80)" and "off" not in c, c
    assert c["unloaded"]["bg"] in ("rgba(0, 0, 0, 0)", "transparent") and c["unloaded"]["border"] == "rgb(107, 118, 137)", c
    # the badge: the team is visible, so it starts as the one dot in the most urgent state (Q-1289-LAYOUTS, Q-1289-ONEDOT) …
    bc = out["badgeCollapsed"]
    assert bc["expanded"] is False and bc["dotShown"] and bc["state"] == "question" and bc["logo"] is None and bc["inTaskbar"] is False, bc
    # … a double click: the logo with up to 6 dots across all personas, +N, a "?" (Q-1289-BADGEFACE)
    be = out["badgeExpanded"]
    assert be["expanded"] and be["logo"].startswith("/api/art/persona%3Acoordinator.svg") and be["dots"] == ["question", "question", "gpu", "working", "working", "working"], be
    assert be["more"] == f"+{out['server']['all'] - 6}" and be["q"] == "?" and be["title"].count("\n") == out["server"]["all"] + 1, be   # a head line, every session, the click hint
    # its "?": the question waited on longest across all personas, then the next, round again; no team overlay opens on it
    assert (out["badgeQ1"]["tab"], out["badgeQ2"]["tab"], out["badgeQ3"]["tab"]) == ("waity2", "waity", "waity2"), (out["badgeQ1"], out["badgeQ2"], out["badgeQ3"])
    assert out["badgeQ1"]["card"] and out["badgeQ1"]["inView"] and out["menuAfterQ"] is False
    # a click elsewhere on the badge: the team overlay, its faces with the same dots (Q-1289-WHERE)
    assert out["menuOpen"] and out["overlayCoord"]["dots"] == b["dots"] and out["overlayCoord"]["more"] == "+2" and out["overlayCoord"]["q"], out["overlayCoord"]
    # the face's own "?": its persona's questions only, the longest-waited first (Q-1289-MULTIQ)
    assert (out["faceQ1"]["tab"], out["faceQ2"]["tab"]) == ("waity2", "waity"), (out["faceQ1"], out["faceQ2"])
    assert out["badgeAgain"]["expanded"] is False and out["remembered"] == "off"
    # Settings › Appearance (Q-1289-LOGO, Q-1289-FACE): the active persona's face first and on, then the built-in marks, "Upload your own", the three places
    p = out["picker"]
    assert p["head"] == "Appearance" and p["logos"][:2] == ["persona", "afos"] and len(p["logos"]) >= 6 and p["on"] == "persona" and p["round"], p
    assert p["imgs"][0].startswith("/api/art/persona%3Acoordinator.svg"), p["imgs"]   # Q-1289-FACE: the face option shows the active persona
    assert p["upload"] == "Upload your own" and p["places"] == ["topleft*", "taskbar", "taskbar-beside"], p
    assert out["pickedHex"]["logo"] == "/api/logo/hex.svg"
    u = out["uploaded"]
    assert u["src"].startswith("/api/logo/upload") and u["round"] == "50%" and u["fit"] == "cover" and u["on"] == "upload", u
    # the taskbar place (Q-1289-WEBTASK): the badge at the left end of AFOS's bottom bar, before the desktop chips, the top left without it
    t = out["taskbar"]
    assert t == {"inTaskbar": True, "leftOfChips": True, "inBar": True, "atLeftEnd": True, "topLeftEmpty": True, "expanded": True, "brandText": "AFOS alpha 0.1"}, t
    assert out["taskbarBeside"] is True and out["backTopLeft"] is True
    assert out["afterReload"]["inTaskbar"] is True and out["afterReload"]["logo"]["place"] == "taskbar"
    # onboarding: a step of its own, before the desk step that starts the shell
    o = out["onboarding"]
    assert o["steps"] == 5 and o["on"] == 4 and "logo" in o["title"].lower() and o["logos"] >= 5 and o["upload"] and o["places"] == 3 and o["next"].startswith("Next"), o
    assert out["lastStep"]["start"] == "Start" and "desk" in out["lastStep"]["title"].lower(), out["lastStep"]
    # no question anywhere: the badge carries its one dot and no "?" — and no stray text after three renders (the DEV live: "null")
    assert out["noQuestionText"] == {"text": "", "q": False, "dots": 1}, out["noQuestionText"]
    # every portrait is cropped, never stretched (the DEV: three portraits "horizontally squished")
    assert out["portraitFit"]["n"] > 0 and out["portraitFit"]["notCover"] == [], out["portraitFit"]
    for f in ("1289-face-coordinator.png", "1289-badge-collapsed.png", "1289-badge-expanded.png", "1289-logo-picker.png", "1289-badge-taskbar.png", "1289-onboarding-logo.png"):
        assert os.path.getsize(os.path.join(shots, f)) > 1000, f
