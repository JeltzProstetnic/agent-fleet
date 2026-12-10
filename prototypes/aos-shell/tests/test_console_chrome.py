"""CFG-1324 (UN-129, the DEV 2026-12-06: "i need font size IN the console to be the size of the font in the textbox i am writing into
and some controls/settings like colors, font sizes, background opacity and color") in a real headless Chrome, offline: a test
server whose "waity" session carries every line kind the console shows (his line, the assistant's text, a tool call, its
result). Measured by tests/console.check.mjs in both layouts (the DEV's desk is columns): the console's text is the input box's size
by default (not the old 12.5 px); the gear in the console's header opens the controls (Q-1324-WHERE); each setting applies —
size, a colour per line kind, the background colour and opacity (Q-1324-COLOURS); a reload keeps them (since CFG-1362 on this
device — localStorage — the server's console.json untouched; tests/test_conlocal_chrome.py covers several devices); Settings ›
Console shows the same values; reset returns everything to the theme. One
screenshot per layout with non-default settings lands where the caller says (CFG1324_SHOTS, default /tmp/claude-1000)."""
import json
import os
import subprocess
import threading

import pytest

import server
from test_dialog_round import FS_STUB
from test_night_server import _exe
from test_qcard_chrome import CHROME, HERE

pytestmark = pytest.mark.skipif(not os.path.exists(CHROME), reason="full Chrome needed")
SHOTS = os.environ.get("CFG1324_SHOTS", "/tmp/claude-1000")


def write_console_log(path):   # 30 turns, each with his line, a tool call, its result and the answer: long enough to scroll
    lines = []
    for i in range(30):   # a command that wrote a file: Claude Code draws it whole (CFG-1380 — one that changed nothing is one dim line)
        log = f"/home/x/step{i}.log"
        lines += [{"type": "user", "message": {"content": f"go on {i}"}},
                  {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": f"t{i}", "name": "Bash", "input": {"command": f"pytest -q step{i} > {log}"}}]}},
                  {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": f"t{i}", "content": ""}]},
                   "toolUseResult": {"stdout": "", "stderr": "", "interrupted": False, "isImage": False, "noOutputExpected": False,
                                     "bashEditDiff": {"files": [{"filePath": log, "hunks": [{"oldStart": 1, "oldLines": 0, "newStart": 1, "newLines": 1, "lines": [f"+{i} passed"]}], "created": True}],
                                                      "moreFiles": 0, "changedFiles": [log]}}},
                  {"type": "assistant", "message": {"content": [{"type": "text", "text": f"Step {i}: " + "a line of the answer. " * 12}]}}]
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
    tr = tmp_path / "waity.jsonl"
    write_console_log(tr)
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


@pytest.mark.parametrize("layout", ["columns", "mosaic"])   # the DEV's desk is columns
def test_the_console_takes_the_input_boxs_size_and_its_settings_in_chrome(desk, layout):
    os.makedirs(SHOTS, exist_ok=True)
    shot = os.path.join(SHOTS, f"cfg1324-{layout}.png")
    r = subprocess.run(["node", os.path.join(HERE, "console.check.mjs"), desk["base"], layout, shot], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:7000])
    assert out["errors"] == [], out["errors"]
    assert out["layout"] == layout and out["consoleView"] and out["kinds"] == ["user", "tool", "result", "assistant"], out
    # the default: the console's text is exactly the input box's size — and no longer the stylesheet's 12.5 px
    d = out["default"]
    assert d["console"] == d["input"] and d["console"] != "12.5px", f"console {d['console']} vs input box {d['input']}"
    assert float(d["console"][:-2]) >= 14, d
    # Q-1324-WHERE: a small gear in the console's header; its popover is closed until clicked, then shows the controls
    g = out["gear"]
    assert g["inHeader"] and g["closedBefore"] and g["openAfter"] and g["controls"] == ["size", "user", "assistant", "tool", "result", "bg", "opacity"], g
    assert g["reset"] == {"text": "Reset to theme", "disabled": True}, "nothing set yet: nothing to reset"
    assert g["sizeShown"] == d["input"][:-2].replace(".0", "") and "same as the input box" in g["sizeNote"], g
    assert out["gearInChatView"] is False, "the gear belongs to the console view: the chat view has none"
    # each setting applies at once, and this device kept it (CFG-1362, the DEV: "stored per machine, not global") — the server's
    # copy, the starting point of a device with nothing of its own, is left as it was (nothing set)
    a = out["applied"]
    assert a["console"]["size"] == "20px", a
    assert a["console"]["colors"] == {"user": "rgb(255, 136, 0)", "assistant": "rgb(201, 211, 226)", "tool": "rgb(0, 255, 0)", "result": "rgb(136, 136, 136)"}, a
    assert a["console"]["bg"] == "rgba(16, 24, 32, 0.4)", a
    assert a["device"] == {"size": 20, "user": "#ff8800", "assistant": None, "tool": "#00ff00", "result": "#888888", "bg": "#101820", "opacity": 0.4}, a
    assert a["server"] == {"size": None, "user": None, "assistant": None, "tool": None, "result": None, "bg": None, "opacity": None}, a
    assert a["popoverStillOpen"], "changing a value keeps the popover open"
    # a reload: the same look, from this device, and Settings › Console shows the same values as the gear's popover
    assert out["afterReload"]["console"] == a["console"], out["afterReload"]
    s = out["settings"]
    assert s["section"] == "Console" and s["values"] == {"size": "20", "user": "#ff8800", "assistant": "#c9d3e2", "tool": "#00ff00", "result": "#888888", "bg": "#101820", "opacity": "40"}, s
    assert s["values"] == out["afterReload"]["popover"], (s, out["afterReload"])
    assert "16 px" in s["sizeNote"] or "input box" in s["sizeNote"], s
    assert os.path.getsize(shot) > 10000, shot
    # reset from Settings: everything back to the theme — the input box's size, the theme's colours and background
    rs = out["reset"]
    assert rs["console"]["size"] == d["input"] and rs["console"]["bg"] == "rgb(10, 12, 16)", rs
    assert rs["console"]["colors"] == {"user": "rgb(232, 236, 242)", "assistant": "rgb(201, 211, 226)", "tool": "rgb(111, 195, 201)", "result": "rgb(124, 135, 154)"}, rs
    assert rs["server"]["custom"] is False and rs["server"]["size"] is None, rs
    assert rs["device"] == {"size": None, "user": None, "assistant": None, "tool": None, "result": None, "bg": None, "opacity": None}, rs
    # the step buttons work from the gear's popover too; the line a reader is at stays his line when the text grows (CFG-1323)
    assert out["stepped"] == {"size": d["input"][:-2].replace(".0", "") + "→" + str(float(d["input"][:-2]) + 1).replace(".0", ""), "console": f"{float(d['input'][:-2]) + 1}px".replace(".0px", "px")}, out["stepped"]
    sk = out["scrollKept"]
    assert sk["before"]["top"] == 300 and sk["before"]["line"] > 0 and sk["after"]["line"] == sk["before"]["line"], sk
