"""CFG-1451 in a real headless Chrome, offline. The user 2026-12-11, verbatim: "click on close on a session tab should end the session,
not kill the window. and the user should be asked: do you want to end this session yes no"; "on yes the x should go red and blink and
on repeated click a messagebox telling user \"session is already shutting down, interrupt shutdown yes no\"." A test server with the
Coordinator and a live project session (alpha); its fleet-session.sh is a stub whose `stop` blocks until a go-file appears (the first
is written by its own `interrupt`, as a driver ended under fleet-session's feet; the second by the check script once it has seen the
× blink) — nothing is typed into any session. Measured by tests/endtab.check.mjs: the question's words, No, Yes → red + blinking
(computed style), kept across a reload, the interrupt question, the interrupt, the end that completes taking the tab from the chat's
row and from a chat widget. The stub's log then shows exactly the calls the clicks made, each with the click as --ordered."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server
from aos import ending
from test_night_server import _exe, calls
from test_pstate import hook, reply, user, write

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium_headless_shell-1200/chrome-headless-shell-linux64/chrome-headless-shell")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + headless Chrome shell needed")
SESSIONS = {"cfg-agent-fleet": 11, "alpha": 21}
STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  stop) n=$(grep -c '^stop' "$STUB/calls.log")
        for i in $(seq 1 2400); do [ -f "$STUB/stop.go.$n" ] && break; sleep 0.05; done
        rc=0; [ -f "$STUB/stop.rc.$n" ] && rc=$(cat "$STUB/stop.rc.$n")
        if [ "$rc" = 0 ]; then echo "stopped $2: pid 21 gone"; else echo "fleet-session: remote-session exited 143 with no message" >&2; fi
        exit "$rc" ;;
  interrupt) echo 4 > "$STUB/stop.rc.1"; touch "$STUB/stop.go.1"
        echo "remote-session: interrupt done: pid 21 stays; told it the shutdown was interrupted (submitted)" >&2
        echo "interrupted $2's shutdown: pid 21 stays; told it the shutdown was interrupted (submitted)" ;;
  *) exit 2 ;;
esac
"""


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    monkeypatch.setenv("SHUTDOWN_FOLLOW_DIR", str(tmp_path / "follow"))
    (tmp_path / "follow").mkdir()
    fs = _exe(tmp_path / "fs.sh", STUB)
    (tmp_path / "list.txt").write_text("".join(f"{n}: busy, pid {pid}, context 30 %\n" for n, pid in SESSIONS.items()))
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
    trs = {pid: tmp_path / f"{n}.jsonl" for n, pid in SESSIONS.items()}
    for pid in trs.values():
        write(pid, hook("Coordinator"), user("go"), reply("**Coordinator** — on it."))
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "busy", "sessionId": f"s-{pid}"}
    app.transcript_for = lambda pid: str(trs[pid]) if pid in trs else None
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path}
    for n in (1, 2):
        (tmp_path / f"stop.go.{n}").touch()   # a stop still blocking in its thread ends
    httpd.shutdown()


def test_the_x_asks_ends_the_session_blinks_red_meanwhile_and_can_be_interrupted(desk):
    shots = os.environ.get("CFG1451_SHOTS") or os.path.join(os.path.dirname(HERE), "shots")
    os.makedirs(shots, exist_ok=True)
    shot = os.path.join(shots, "cfg1451-ending.png")
    r = subprocess.run(["node", os.path.join(HERE, "endtab.check.mjs"), desk["base"], str(desk["tmp"]), shot], capture_output=True, text=True, timeout=400)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    # before: a plain ×, titled for what it does now
    assert out["before"]["present"] and not out["before"]["ending"] and "end this session" in out["before"]["title"], out["before"]
    # the question, word for word; No changes nothing
    assert out["q1"] == ending.END_Q, out["q1"]
    assert out["afterNo"]["present"] and not out["afterNo"]["ending"] and out["afterNo"]["dialogHidden"] and out["afterNo"]["job"] is None, out["afterNo"]
    # Yes: red and blinking at once, the job running on the server
    assert out["afterYes"]["ending"] and out["afterYes"]["color"] == "rgb(229, 83, 75)" and out["afterYes"]["animation"] == "blink", out["afterYes"]
    assert "interrupt" in out["afterYes"]["title"] and out["jobRunning"] == "running"
    # a reload keeps it (the state is the session's, read on the server)
    assert out["afterReload"]["ending"] and out["afterReload"]["animation"] == "blink", out["afterReload"]
    # the second click asks about interrupting; No leaves it; Yes interrupts — the × back to normal, the tab stays
    assert out["q2"] == ending.INTERRUPT_Q, out["q2"]
    assert out["afterNo2"]["ending"] and out["afterNo2"]["job"] == "running", out["afterNo2"]
    assert out["afterInterrupt"]["present"] and not out["afterInterrupt"]["ending"] and out["afterInterrupt"]["job"] == "interrupted", out["afterInterrupt"]
    assert "interrupted" in out["afterInterrupt"]["toast"] and "stays" in out["afterInterrupt"]["toast"], out["afterInterrupt"]["toast"]
    # the end from a chat widget's tab (the automatic tab moved there, CFG-1455): the same question, its × red and blinking there; the
    # end that completes takes the tab from the widget, and it does not come back to the row
    assert out["widgetBefore"] == {"rowTab": False, "title": out["before"]["title"]}, out["widgetBefore"]
    # the Coordinator's own session (Home) in a widget: its × leaves the widget, asks nothing, ends nothing
    assert out["homeX"] == {"title": "close tab", "dialog": False, "job": None}, out["homeX"]
    assert out["q3"] == ending.END_Q
    assert out["widgetEnding"]["ending"] and "interrupt" in out["widgetEnding"]["title"] and out["widgetEnding"]["animation"] == "blink" \
        and out["widgetEnding"]["color"] == "rgb(229, 83, 75)", out["widgetEnding"]
    assert out["afterDone"] == {"tab": False, "widgetTab": False, "toast": out["afterDone"]["toast"], "closed": {"alpha": {"sid": "21:s-21", "jobs": []}}}, out["afterDone"]
    assert "ended" in out["afterDone"]["toast"], out["afterDone"]["toast"]
    assert out["afterPoll"]["tab"] is False
    # the clicks, as the stub saw them: two ends and one interrupt, each with the click as the typing gate's --ordered words
    assert calls(desk["tmp"], "stop") == [["stop", "alpha", "--ordered", ending.words("end", "alpha")]] * 2, calls(desk["tmp"], "stop")
    assert calls(desk["tmp"], "interrupt") == [["interrupt", "alpha", "--ordered", ending.words("interrupt", "alpha")]], calls(desk["tmp"], "interrupt")
    assert os.path.getsize(shot) > 1000
