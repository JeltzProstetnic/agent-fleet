"""CFG-1457 part 1 in a real headless Chrome, offline. The user 2026-12-11, verbatim: "oh and wait until thit shows in the console then
send this one - thats not the level of automation i would have expected in 2026"; "i should not need to press sdend again for
something easily automatable and predictable"; "it is a common use case to type two lines in short succession, cant be so
hard, thats what i ordered the queue for". A test server whose fake driver types ~3 s per 1,000 characters and writes each line
it typed into the session's transcript (a file under tmp_path; no real session). Two lines 1 s apart, the first 2,000
characters: the second waits in AFOS's queue ("waits for the line before it"), goes in by itself after the first, both leave
the queue once the transcript shows them, and no "send again" ever shows. Measured by tests/sendqueue.check.mjs."""
import json
import os
import shutil
import stat
import subprocess
import threading

import pytest

import server

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")

# the fake driver: `send <project> <line> --ordered …` types for a while, then the line is in the project's transcript
STUB = """#!/usr/bin/env bash
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  send) echo "start $(date +%s.%N) ${3:0:16}" >> "$STUB/timeline"
        if [ "${#3}" -gt 1000 ]; then sleep 3; else sleep 0.4; fi
        /usr/bin/python3 -c 'import json, sys; print(json.dumps({"type": "user", "message": {"content": sys.argv[1]}}))' "$3" >> "$STUB/$2.jsonl"
        echo "end $(date +%s.%N) ${3:0:16}" >> "$STUB/timeline"
        echo "sent to $2" ;;
  *) exit 2 ;;
esac
"""


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = tmp_path / "fs.sh"
    fs.write_text(STUB)
    fs.chmod(fs.stat().st_mode | stat.S_IEXEC)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\nslowpoke: idle, pid 21, context 30 %\n")
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| slowpoke | P1 | — | `~/s` | x | w | code | active | n |\n")
    for d in ("c", "s"):
        (tmp_path / d).mkdir()
    tr = tmp_path / "slowpoke.jsonl"
    tr.write_text("\n".join(json.dumps(r) for r in [
        {"type": "user", "message": {"content": "hello"}},
        {"type": "assistant", "message": {"content": [{"type": "text", "text": "on it"}]}}]) + "\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "idle", "sessionId": f"s-{pid}"}   # never the host's /proc
    app.transcript_for = lambda pid: str(tr) if pid == 21 else None
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "tr": tr}
    httpd.shutdown()


def test_two_lines_in_short_succession_go_in_by_themselves_in_order(desk):
    shot = os.environ.get("CFG1457_SHOT") or str(desk["tmp"] / "sendqueue.png")
    r = subprocess.run(["node", os.path.join(HERE, "sendqueue.check.mjs"), desk["base"], shot], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:5000])
    assert out["errors"] == [], out["errors"]
    assert out["everAgain"] is False, f"a 'send again' showed: {out['trace']}"
    second = out["labels"].get("and the second line", [])
    assert "waits for the line before it" in second, f"the second line never said it waits: {out['labels']}"
    assert not any(s.startswith("not ") or "refused" in s or "wait until" in s for v in out["labels"].values() for s in v), out["labels"]
    assert out["emptyAt"] is not None and out["emptyAt"] < 15000, f"the queue did not empty by itself: {out['trace']}"
    users = [json.loads(l)["message"]["content"] for l in desk["tr"].read_text().splitlines() if '"user"' in l]
    print("transcript user lines:", [u[:30] for u in users])
    assert len(users) == 3 and users[1].startswith("a long line") and users[2].startswith("and the second line"), users


# the same fake driver, except that it refuses a long line (a dialog, as remote-session.sh says it) while <stub>/refuse exists
HOLD_STUB = STUB.replace('  send) echo "start', '  send) if [ -f "$STUB/refuse" ] && [ "${#3}" -gt 1000 ]; then sleep 3; '
                         'echo "remote-session: refused: pid 21 shows a dialog — nothing typed" >&2; exit 3; fi\n        echo "start')


def test_lines_behind_a_refused_line_are_held_and_one_send_again_sends_them_all(desk):
    """CFG-1457 hold (decided on the user's "i should not need to press send again for something easily automatable and
    predictable"): before, the line queued behind a refused one was refused too ("not sent — the line before it was not
    delivered") and needed its own "send again"."""
    assert HOLD_STUB != STUB
    fs = desk["tmp"] / "fs.sh"
    fs.write_text(HOLD_STUB)
    (desk["tmp"] / "refuse").write_text("")
    shot = os.environ.get("CFG1457_HOLD_SHOT") or str(desk["tmp"] / "sendhold.png")
    r = subprocess.run(["node", os.path.join(HERE, "sendhold.check.mjs"), desk["base"], str(desk["tmp"]), shot], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:5000])
    assert out["errors"] == [], out["errors"]
    q = out["queued"]
    assert [x["state"] for x in q][1:] == ["waits for the line before it"], q
    ref = out["refused"]
    assert ref[0]["state"] == "waits for your answer" and ref[0]["again"] and ref[0]["x"], ref
    held = "held — goes in by itself after the line before it"
    assert ref[1] == {"text": "and the second line", "state": held, "again": False, "x": False}, f"held, no button: {ref}"
    h = out["held"]
    assert [(x["text"], x["state"], x["again"]) for x in h[1:]] == [("and the second line", held, False), ("a third one", held, False)], h
    assert out["after"] == [] and out["emptyMs"] is not None and out["emptyMs"] < 15000, f"the queue did not empty by itself: {out['after']}"
    sends = [p for p in out["posts"] if p["url"].endswith("/send")]
    print("posts:", sends)
    assert [p["text"] for p in sends] == ["a long line to t", "and the second l", "a third one", "a long line to t"], sends
    assert sends[-1]["again"] is not None and all(p["again"] is None for p in sends[:-1]), f"send again names the refused send: {sends}"
    users = [json.loads(l)["message"]["content"] for l in desk["tr"].read_text().splitlines() if '"user"' in l]
    print("transcript user lines:", [u[:30] for u in users])
    assert len(users) == 4 and users[1].startswith("a long line") and users[2].startswith("and the second line") \
        and users[3].startswith("a third one"), users   # each with its [AFOS view: …] line (CFG-1441)
