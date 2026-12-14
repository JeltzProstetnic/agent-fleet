"""CFG-1321 in a real headless Chrome, offline, with a FAKE second machine (the `two` fixture of test_machines_server: the Z8's
snapshot, views and verbs answered by a fake runner — no ssh, no real session). Measured by tests/machines.check.mjs: a chip on
every session tab with one look per machine, two tabs for lab (WSL and Z8), a Z8 session's chat with its input on, a
session outside tmux on the Z8 read-only with its input off, Start it on WSL ▾ with "on Z8" under it (and the click starting it
there), the Z8 going silent greying its tabs and switching their input off until it answers again, the warning at six sessions
across both machines. The screenshot lands in shots/ (gitignored) or $CFG1321_SHOTS."""
import json
import os
import shutil
import subprocess

import pytest

from test_machines_server import two  # noqa: F401 — the server with the fake Z8

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def test_chips_two_tabs_readonly_grey_start_menu_and_the_warning_in_chrome(two):  # noqa: F811
    open(os.path.join(two["app"].cfg.state_dir, "onboarded"), "w").close()
    shots = os.environ.get("CFG1321_SHOTS") or os.path.join(os.path.dirname(HERE), "shots")
    os.makedirs(shots, exist_ok=True)
    shot = os.path.join(shots, "cfg1321-two-machines.png")
    r = subprocess.run(["node", os.path.join(HERE, "machines.check.mjs"), two["base"], shot], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-12000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:8000])
    assert out["errors"] == [], out["errors"]
    f = out["first"]
    # two tabs for lab, one per machine; every session tab wears its machine's chip, each machine its own hue
    assert {"lab", "lab@z8", "notes@z8", "secret@z8", "loose@z8", "cfg-agent-fleet"} <= set(f["tabs"]), f["tabs"]
    assert f["names"]["lab"] == f["names"]["lab@z8"], "the Z8 tab is named after its project; the chip says where"
    assert f["chips"]["cfg-agent-fleet"]["label"] == "WSL" and f["chips"]["lab"]["label"] == "WSL" and f["chips"]["lab@z8"]["label"] == "Z8"
    assert f["chips"]["cfg-agent-fleet"]["id"] == "wsl" and f["chips"]["lab@z8"]["id"] == "z8"
    assert f["chips"]["lab"]["hue"] != f["chips"]["lab@z8"]["hue"] and f["chips"]["lab"]["hue"] == f["chips"]["cfg-agent-fleet"]["hue"], f["chips"]
    assert all(f["chips"][t] for t in f["tabs"] if not t.startswith("persona:")), "a chip on EVERY session tab (Q-1321-1)"
    assert f["unreach"] == [] and f["activeTab"] == "cfg-agent-fleet"
    assert "on Z8" in f["titles"]["lab@z8"] and "on WSL" in f["titles"]["lab"]
    # the Z8 session: its transcript over the hop, the input on and addressed
    z = out["z8"]
    assert z["tab"] == "lab@z8" and z["disabled"] is False and z["sendDisabled"] is False and z["ro"] is None and z["msgs"] >= 1, z
    assert z["placeholder"] == "Write to the lab session on Z8", z["placeholder"]
    # outside tmux there: read-only, the reason in the log and as the placeholder (Q-1321-7)
    l = out["loose"]
    assert l["disabled"] is True and l["sendDisabled"] is True and "runs outside tmux on Z8" in l["ro"] and "type in its terminal" in l["ro"], l
    assert l["placeholder"] == l["ro"]
    # Start it ▾ (Q-1321-6): WSL is the default for now, Z8 under the ▾; the click starts it there
    s = out["start"]
    assert s["main"] == "Start it on WSL" and s["def"] == "wsl" and s["hidden"] is True and "life has no live session on WSL." in s["sys"], s
    # CFG-1530: last in the pick, the same project on the Z8's local LLM (not a machine: no data-machine)
    assert s["others"] == [{"id": "z8", "text": "on Z8", "disabled": False},
                           {"text": "on the Z8 model (local)", "disabled": False}], s["others"]
    assert "Starting life on Z8" in s["toast"]
    assert ("z8", "start", {"project": "life", "ordered": "start life on Z8 (clicked in aos-shell)"}) in two["fake"].calls, "the server sent the start to the Z8"
    # the Z8 silent: every Z8 tab grey (never a WSL one), the chat's input off with since when; back when it answers (Q-1321-3)
    d = out["down"]
    assert sorted(d["unreach"]) == ["lab@z8", "loose@z8", "notes@z8", "secret@z8"], d["unreach"]
    assert d["chat"]["disabled"] is True and "Z8 has not answered since" in d["chat"]["ro"] and "input off" in d["chat"]["ro"], d["chat"]
    assert "Z8 has not answered since" in d["titles"]["lab@z8"]
    b = out["back"]
    assert b["unreach"] == [] and b["chat"]["disabled"] is False and b["chat"]["ro"] is None, b
    # six sessions across both machines: the warning names both counts (Q-1321-10), once — not again a poll later
    assert out["warn"] == "6 sessions run at once (2 on WSL, 4 on Z8) — more than 5 is a lot of context switching and token burn", out["warn"]
    assert out["warnAgain"]["hidden"] is True or "6 sessions" not in out["warnAgain"]["text"], out["warnAgain"]
    assert out["fleet"]["machines"]["multi"] is True and out["fleet"]["live_total"] == 6 and out["fleet"]["by"] == {"wsl": 2, "z8": 4}
    assert os.path.getsize(shot) > 1000
