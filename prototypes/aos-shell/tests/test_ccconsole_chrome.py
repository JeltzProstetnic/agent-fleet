"""CFG-1380 / CFG-1378 in a real headless Chrome, offline: a test server whose "waity" session's transcript is
tests/ccfixture.py's (one example of every kind real transcripts hold). Measured by tests/ccconsole.check.mjs: the console's
innerText — what the reader sees — is Claude Code's normal view: every SHOWN- marker, no HIDDEN- one, no escape, Claude Code's
● ⎿ ❯ and not AFOS's old ▸ └; pytest's red F and green dot are red and green; the Edit's diff has its line numbers and Claude
Code's red and green line backgrounds; the fold opens on a click with its colours. One screenshot lands where the caller says
(CFG1380_SHOTS, default the worktree's tmp/)."""
import json
import os
import subprocess
import threading

import pytest

import ccfixture
import server
from test_ccconsole import markers
from test_condiff_chrome import CSWAP, SIDECAR
from test_dialog_round import FS_STUB
from test_night_server import _exe
from test_qcard_chrome import CHROME, HERE

pytestmark = pytest.mark.skipif(not os.path.exists(CHROME), reason="full Chrome needed")
SHOTS = os.environ.get("CFG1380_SHOTS", os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(HERE))), "tmp"))


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", FS_STUB)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\nwaity: idle, pid 14, context 30 %\n")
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
    # the statusline's marks as the user's machine has them with AFK switched on (CFG-1380): the persona (a five-letter name,
    # as measured), ~/.afd-afk, a GPI job
    (tmp_path / ".afd-afk").write_text("2026-12-08T22:01:00.000Z\n")
    (tmp_path / ".claude" / "foundation").mkdir()
    (tmp_path / ".claude" / "foundation" / "personas.md").write_text("### Robin\n- **Color**: bright-yellow\n")
    (tmp_path / ".claude" / ".active-persona").write_text("Robin")
    (tmp_path / ".claude" / ".gpi-state.json").write_text(json.dumps({"updated": 4102444800, "ops": {
        "v": {"label": "Voice batch", "pct": 5, "detail": "IndexTTS-2", "started": 2}}}))
    tr = ccfixture.write(tmp_path / "waity.jsonl")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "idle", "sessionId": f"s-{pid}"}   # never the host's /proc
    app.transcript_for = lambda pid: str(tr) if pid == 14 else None
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "cfg": cfg}
    httpd.shutdown()


def test_the_console_reads_as_claude_codes_normal_view_in_chrome(desk):
    os.makedirs(SHOTS, exist_ok=True)
    shot = os.path.join(SHOTS, "cfg1380-console.png")
    r = subprocess.run(["node", os.path.join(HERE, "ccconsole.check.mjs"), desk["base"], shot], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps({k: v for k, v in out.items() if k != "text"}, indent=1, ensure_ascii=False)[:5000])
    assert out["errors"] == [], out["errors"]
    text = out["text"]
    hidden, want = markers(text, "HIDDEN"), markers(json.dumps(ccfixture.rows()), "SHOWN")
    missing = [w for w in want if w not in text]
    print(f"Chrome innerText: {len(want) - len(missing)} of {len(want)} SHOWN- markers, {len(hidden)} HIDDEN- markers")
    assert hidden == [] and missing == [], (hidden, missing)
    assert "\x1b" not in text and "▸" not in text and "└" not in text
    assert "● Bash(pytest -q --color=yes tests || true)\n  ⎿  F." in text and "❯ run the failing test SHOWN-PROMPT" in text, text[:1500]
    assert "  Searched for 3 patterns, read 1 file, listed 1 directory, ran 1 shell command\n" in text, "the dim line reads as Claude Code's — no hint in it"
    assert "click to expand" not in text and "ctrl+o" not in text, "no key hint on screen: a fold line is '… +N lines'"
    assert "● Monitor(watch the log)\n  ⎿  Monitor started · task t · timeout 1800s" in text, text[-3000:]
    assert '● Monitor event: "SHOWN-event"' in text and "✻ Waiting for 2 background agents to finish" in text, text[-3000:]
    # the live page's drawing, line by line, is the golden drawing — the opened fold being the only difference
    with open(os.path.join(HERE, "fixtures", "cc_console_golden.txt"), encoding="utf-8") as fh:
        golden = fh.read().rstrip("\n").split("\n")
    drawing = out["drawing"]
    first = next((i for i, (a, b) in enumerate(zip(drawing, golden)) if a != b), None)
    print(f"drawing {len(drawing)} lines, golden {len(golden)}, first difference at {first}")
    assert drawing == golden, (first, drawing[first - 2:first + 3] if first is not None else None, golden[first - 2:first + 3] if first is not None else None)
    # pytest's colours, as the terminal shows them (Windows Terminal's Campbell red and green); the command ended well (|| true),
    # so a green dot; the file it changed under its output, as Claude Code draws a shell command that changed files
    p = out["pytest"]
    assert [(s["t"].strip(), s["cls"], s["color"]) for s in p["spans"]] == [
        ("F", "a-f1", "rgb(197, 15, 31)"), (".", "a-f2", "rgb(19, 161, 14)"), ("[100%]", "a-f1", "rgb(197, 15, 31)")], p["spans"]
    assert p["dot"] == "rgb(78, 186, 101)", p
    assert p["more"] == "… +10 lines" and p["restHidden"] is True, p
    assert p["changed"] == ["  ⎿  Created tests/.pytest_cache/v/cache/lastfailed (+3 -0)", "      1 +{", '      2 +  "tests/test_guard.py::test_zero": true', "      3 +}"], p["changed"]
    e = out["editErr"]
    assert e["first"] == "  ⎿  String to replace not found in file. SHOWN-edit-error" and e["dot"] == "rgb(255, 107, 128)" and e["errColor"] == "rgb(255, 107, 128)", \
        f"a failed Edit: red dot, its error red: {e}"
    # the Edit: numbered lines on Claude Code's diff backgrounds
    d = out["diff"]
    assert [(x["text"], x["num"]) for x in d] == [(" 1  def ok(n):", " 1"), (" 2 -    return n > 0", " 2"), (" 2 +    return n >= 0", " 2")], d
    assert d[1]["bg"] == "rgb(122, 41, 54)" and d[2]["bg"] == "rgb(34, 92, 43)" and d[0]["bg"] == "rgba(0, 0, 0, 0)", d
    s = out["status"]
    segs = {x["key"]: x for x in s["segs"]}
    assert list(segs) == ["project", "model", "context", "status", "persona", "afk", "week", "gpi", "five"], list(segs)
    assert segs["afk"]["text"] == "[AFK]" and segs["afk"]["color"] == "rgb(231, 72, 86)", segs["afk"]   # bright red, as \033[91m
    assert segs["persona"]["text"] == "Robin" and segs["persona"]["color"] == "rgb(249, 241, 165)", segs["persona"]   # bright yellow
    assert segs["gpi"]["text"] == "[Voice batch 5% IndexTTS-2]", segs["gpi"]
    assert s["tops"] == 1 and s["rows"] == 1 and s["fiveLast"], f"the status line stays one row, the 5-h window last: {s}"
    assert all(s["inView"][k] for k in ("project", "model", "context", "persona", "afk", "five")), \
        f"[AFK] and the core are on screen: {s['inView']}, box {s['box']}, widths {[(x['key'], x['w']) for x in s['segs']]}"
    g = out["gutters"]
    assert all(x["bg"] == "rgba(0, 0, 0, 0)" for x in g.values()), f"a gutter glyph drawn as a badge: {g}"
    assert abs(g["tool"]["cells"] - 2) <= 0.3 and abs(g["user"]["cells"] - 2) <= 0.3 and abs(g["result"]["cells"] - 5) <= 0.3, g
    o = out["opened"]
    assert o["hidden"] is False and o["lines"] == 10 and o["failedColor"] == "rgb(197, 15, 31)" and o["hint"] is None, o
    assert os.path.getsize(shot) > 10000, shot
