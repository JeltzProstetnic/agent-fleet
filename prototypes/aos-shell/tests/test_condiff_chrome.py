"""CFG-1271 (UN-129, the DEV 2026-12-06: "the current afos console has no colors for diffs, its status line is not showing most of
the info we show here (project name is shown, then model is missing, exact session token use (gpi) is missing, exact account
weekly token use is missing, … exact 5h window numbers and bar and reset time is missing") in a real headless Chrome,
offline: a test server whose "waity" session's transcript has an Edit and a Write, a statusline sidecar with every CFG-1271
key and a cswap status.json. Measured by tests/condiff.check.mjs in both layouts (the DEV's desk is columns): the Edit shows as a
diff — unchanged dim, removed red, added green — between the tool call and its result; the Write as added lines; the status
line at the console's bottom carries project, model, the context bar with the exact tokens, the account's weekly use with its
reset, and the 5-h window's bar, number and reset; it stays visible while the reader scrolls up; a console result colour
set under the gear (CFG-1324) colours the diff's unchanged lines too. One screenshot per layout lands where the caller says
(CFG1271_SHOTS, default /tmp/claude-1000)."""
import json
import time
import os
import subprocess
import threading

import pytest

import server
from test_dialog_round import FS_STUB
from test_night_server import _exe
from test_qcard_chrome import CHROME, HERE

pytestmark = pytest.mark.skipif(not os.path.exists(CHROME), reason="full Chrome needed")
SHOTS = os.environ.get("CFG1271_SHOTS", "/tmp/claude-1000")
SIDECAR = {"pct": 29, "remaining": 71, "size": 1000000, "used_k": 299, "used_tokens": 299123, "model": "Opus 4.7 (1M context)",
           "five_hour_pct": 42, "five_hour_reset": "07:33", "five_hour_resets_at": 1793000000, "seven_day_pct": 57,
           "account": "ultra", "cols": 209, "cols_src": "COLUMNS"}
CSWAP = {"activeAccountNumber": 1, "accounts": [{"number": 1, "email": "x@example.org", "alias": "ultra", "active": True, "plan": {"label": "Ultra"},
         "usage": {"sevenDay": {"pct": 52.0, "clock": "Dec 8 21:59", "countdown": "4d 18h", "expectedPct": 32.0, "aheadOfPace": True},
                   "fiveHour": {"pct": 42.0, "clock": "07:33", "countdown": "3h 58m"}}}]}


def write_console_log(path):   # his line, an Edit with its diff, a Write, the answer — then filler turns so the log scrolls
    lines = [{"type": "user", "message": {"content": "fix the guard"}},
             {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "e1", "name": "Edit", "input": {
                 "file_path": "/home/x/guard.py", "old_string": "def ok(n):\n    return n > 0\n", "new_string": "def ok(n):\n    return n >= 0\n"}}]}},
             {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "e1", "content": "The file /home/x/guard.py has been updated."}]}},
             {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "w1", "name": "Write", "input": {
                 "file_path": "/home/x/NOTE.md", "content": "# Note\n\nzero counts as ok now\n"}}]}},
             {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "w1", "content": "File created successfully at: /home/x/NOTE.md"}]}},
             {"type": "assistant", "message": {"content": [{"type": "text", "text": "Done: the guard takes zero, and a note says so."}]}}]
    for i in range(24):
        lines += [{"type": "user", "message": {"content": f"go on {i}"}},
                  {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": f"t{i}", "name": "Bash", "input": {"command": f"pytest -q step{i}"}}]}},
                  {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": f"t{i}", "content": f"{i} passed"}]}},
                  {"type": "assistant", "message": {"content": [{"type": "text", "text": f"Step {i}: " + "a line of the answer. " * 8}]}}]
    path.write_text("\n".join(json.dumps(l) for l in lines) + "\n")


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", FS_STUB)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\nwaity: busy, pid 14, context 30 %\n")
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| waity | P1 | — | `~/w` | x | w | code | active | n |\n")
    for d in ("c", "w"):
        (tmp_path / d).mkdir()
    (tmp_path / ".claude").mkdir()
    (tmp_path / ".claude" / ".context-budget-s-14.json").write_text(json.dumps(SIDECAR))
    st = tmp_path / ".local" / "state" / "cswap-fleet"
    st.mkdir(parents=True)
    (st / "status.json").write_text(json.dumps(CSWAP))
    # CFG-1659: a running background job — its segment must stay readable in a narrow console
    (tmp_path / ".claude" / ".gpi-state.json").write_text(json.dumps({"ops": {"j": {
        "label": "Z8 run.sh gate", "pct": 40, "detail": "suite 7", "started": time.time()}}, "updated": time.time()}))
    tr = tmp_path / "waity.jsonl"
    write_console_log(tr)
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "busy" if pid == 14 else "idle", "sessionId": f"s-{pid}"}   # never the host's /proc
    app.transcript_for = lambda pid: str(tr) if pid == 14 else None
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "cfg": cfg}
    httpd.shutdown()


@pytest.mark.parametrize("layout", ["columns", "mosaic"])   # the DEV's desk is columns
def test_coloured_diffs_and_the_full_status_line_in_chrome(desk, layout):
    os.makedirs(SHOTS, exist_ok=True)
    shot = os.path.join(SHOTS, f"cfg1271-{layout}.png")
    r = subprocess.run(["node", os.path.join(HERE, "condiff.check.mjs"), desk["base"], layout, shot], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:7000])
    assert out["errors"] == [], out["errors"]
    assert out["layout"] == layout and out["consoleView"], out
    # the stream: his line, the Edit, its ⎿ result (the diff inside it, CFG-1380), the Write, its result, the answer
    assert out["kinds"][:6] == ["user", "tool", "result", "tool", "result", "assistant"], out["kinds"]
    # the Edit's diff, as Claude Code draws it: the summary, the def line unchanged (dim, the result colour), the old return on
    # Claude Code's red, the new one on its green (diffRemoved / diffAdded); this older row has no structured patch: no numbers
    d = out["diff"]
    assert d["summary"] == "Added 1 line, removed 1 line", d
    assert [l["cls"] for l in d["lines"]] == ["dl ctx", "dl del", "dl add"], d
    assert [l["text"] for l in d["lines"]] == ["  def ok(n):", " -    return n > 0", " +    return n >= 0"], d
    assert d["lines"][0]["color"] == "rgb(124, 135, 154)" and d["lines"][0]["bg"] == "rgba(0, 0, 0, 0)", d
    assert d["lines"][1]["bg"] == "rgb(122, 41, 54)" and d["lines"][2]["bg"] == "rgb(34, 92, 43)", d
    # the Write that creates: "Wrote N lines to path" and its lines, numbered
    assert out["write"]["summary"] == "Wrote 3 lines to /home/x/NOTE.md", out["write"]
    # one space after the number, as Claude Code draws a Write's preview (captured 2026-12-09: "       1 # Claude Code …")
    assert [(l["cls"], l["text"]) for l in out["write"]["lines"]] == [("cd", " 1 # Note"), ("cd", " 2 "), ("cd", " 3 zero counts as ok now")], out["write"]
    # the status line, in the real statusline's order and words
    s = out["status"]
    assert s["inConsole"] and s["atBottom"], s
    segs = {x["key"]: x for x in s["segs"]}
    assert list(segs) == ["project", "model", "context", "status", "week", "gpi", "five"], list(segs)
    assert segs["gpi"]["text"] == "[Z8 run.sh gate 40% suite 7]", segs["gpi"]
    # CFG-1659 (2026-12-22: the job was not visible — the panes were narrower): on a narrow console the state and the weekly
    # window give way before the job; the 5-h segment stays
    n = out["narrow"]
    assert n["gpiWidth"] >= 8 * n["ch"] and n["gpiWidth"] >= n["weekWidth"], n
    assert n["fiveVisible"], n
    assert segs["project"]["text"] == "waity" and segs["model"]["text"] == "[Opus 4.7 (1M context)]", segs
    assert segs["context"]["text"] == "▓▓▓░░░░░░░ 299k/1000k (29%)" and segs["context"]["band"] == "green", segs["context"]
    assert "299,123 tokens" in segs["context"]["title"], segs["context"]
    assert segs["status"]["text"] == "busy"
    assert segs["week"]["text"] == "⇄ ultra 57% ↻ Dec 8 21:59" and segs["week"]["band"] == "cyan", segs["week"]   # the session's own 57 over cswap's 52; cswap's clock
    assert segs["five"]["text"] == "5h ▓▓▓▓░░░░░░ 42% ↻ 07:33" and segs["five"]["band"] == "green", segs["five"]
    assert s["fiveAtRight"], "the 5-h segment is the rightmost thing on the line, as in the real console"
    # it stays in view while the reader scrolls up (sticky to the console's bottom), and comes back to the end with the log
    assert s["stickyVisible"]["top"] == 0 and s["stickyVisible"]["visible"], s["stickyVisible"]
    # the gear's result colour (CFG-1324) colours the diff's unchanged lines too; the red and green backgrounds stay
    f = out["followsResultColour"]
    assert f["ctx"] == "rgb(136, 136, 136)" and f["delBg"] == "rgb(122, 41, 54)" and f["addBg"] == "rgb(34, 92, 43)", f
    assert os.path.getsize(shot) > 10000, shot
