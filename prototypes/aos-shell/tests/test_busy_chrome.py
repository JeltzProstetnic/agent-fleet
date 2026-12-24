"""CFG-1717 in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The user 2026-12-23: "the afos console
is missing a "thinking or Whatchamaliting" blinker / progress indicator and the chat a "working or thinking" blinking dots" …
"do the working / thinking indicator." Measured by tests/busy.check.mjs, the sessions' states rewritten in the page's own polls:
while a session runs a turn its chat (the Coordinator's Home chat, a chat widget) ends in animated dots and its console view shows
"✻ working…" above the status line; idle or at a question they go — in place: the input box stays, the log grows one line at most,
no other node is touched or re-made; still under prefers-reduced-motion. No real session or file of the user's is touched."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
LINE = 21   # one line of the chat's text: 14 px at line-height 1.45


def _in_place(step, s):
    assert s["mut"] == [] and s["fresh"] == [] and s["imgs"] == 0, (step, s)


def test_working_dots_in_the_chat_and_a_blinker_in_the_console(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "busy.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:8000])
    assert out["errors"] == [], out["errors"]
    # alpha works: the widget's log ends in the dots and the word; the idle Coordinator's Home chat has none
    s = out["start"]
    assert s["home"]["tab"] == "cfg-agent-fleet" and s["home"]["shown"] is False, s["home"]
    w = s["widget"]
    assert w["tab"] == "alpha" and w["shown"] and w["cls"] == "busy-dots" and w["text"] == "working" and w["last"], w
    # the Coordinator starts working: within a fleet-state poll the Home chat's last line is the dots — animated, in the
    # session dots' working cyan, one line high; the input box did not move, the log grew one line at most, nothing else touched
    assert out["homeOnMs"] is not None and out["homeOnMs"] <= 7000, out["homeOnMs"]
    b, a = out["homeOn"]["before"], out["homeOn"]["after"]
    assert a["shown"] and a["last"] and a["text"] == "working" and a["h"] <= 16, a
    assert a["anim"] == ["busydot"] * 3 and a["colour"].startswith("rgb(111, 195, 201)"), a
    assert a["barTop"] == b["barTop"], (b["barTop"], a["barTop"])
    assert 0 < a["end"] - b["end"] <= LINE and a["firstTop"] == b["firstTop"], (b, a)   # one line more at the end; nothing above moved
    assert a["atEnd"], "a log at its end keeps following it"
    _in_place("home on", out["homeOn"]["seen"])
    _in_place("home steady", out["homeSteady"])
    # idle again, then alpha at a question (not work): the dots go, in place
    assert out["homeOffMs"] is not None and out["homeOff"]["after"]["shown"] is False and out["homeOff"]["after"]["barTop"] == b["barTop"], out["homeOff"]
    _in_place("home off", out["homeOff"]["seen"])
    assert out["widgetOffMs"] is not None and out["widgetOff"]["after"]["shown"] is False, out["widgetOff"]
    _in_place("widget off", out["widgetOff"]["seen"])
    # CFG-1736: the turn ends with a background shell still running ("shell"): the chat's dots go and the tab's dot blinks idle
    assert out["homeShellOnMs"] is not None and out["homeShellOffMs"] is not None and out["homeShell"]["shown"] is False, out["homeShell"]
    assert "idle" in out["dotShell"]["cls"] and out["dotShell"]["anim"] == "ccidle", out["dotShell"]
    # the console view, right above its status line. Idle (the user 17:58: "an empty line in the console with a idling animation
    # glyph"): the prompt's ❯ and a blinking cursor in Claude Code's success green
    i = out["conIdle"]
    assert out["conIdleMs"] is not None and i["state"] == "cl idle" and i["count"] == 1 and i["aboveStatus"], i
    assert i["glyph"] == "❯ █" and i["colour"] == "rgb(78, 186, 101)" and i["anim"] == "ccidle", i
    # working: Claude Code's own working line — its spinner frames cycling (read from its binary, busy.js), one of its verbs,
    # in its "claude" orange, and the seconds since his line, counting with nothing written to the page
    c = out["conOn"]
    assert out["conOnMs"] is not None and out["conOnMs"] <= 7000 and c["state"] == "cl busy" and c["count"] == 1 and c["aboveStatus"], c
    assert c["verb"].endswith("…") and c["colour"] == "rgb(215, 119, 87)" and c["anim"] == "ccspin", c
    spinner = {"·", "✢", "*", "✶", "✻", "✽"}
    assert set(out["conFrames"]) <= spinner and len(out["conFrames"]) >= 5, out["conFrames"]
    later = out["conLater"]
    assert abs(int(c["elapsed"].rstrip("s")) - c["expect"]) <= 1 and abs(int(later["elapsed"].rstrip("s")) - later["expect"]) <= 1, (c, later)
    assert int(later["elapsed"].rstrip("s")) >= int(c["elapsed"].rstrip("s")) + 2 and later["verb"] == c["verb"] and later["secW"] > 0, (c, later)
    _in_place("console counting", out["conCount"])
    # the same place for both lines: the status line and the input box did not move
    assert c["statusTop"] == i["statusTop"] and c["barTop"] == i["barTop"], (i, c)
    # CFG-1736: a new turn (a background task's notification after his line) counts from its own start, not from his old line
    n = out["conNewTurn"]
    assert out["conNewTurnMs"] is not None and n["state"] == "cl busy" and n["count"] == 1, n
    assert abs(int(n["elapsed"].rstrip("s")) - n["expect"]) <= 1 and n["oldExpect"] - n["expect"] >= 5, n
    # the turn over, a background shell still running ("shell"): the idle line, not the working one — as Claude Code shows it
    sh = out["conShell"]
    assert out["conShellMs"] is not None and sh["state"] == "cl idle" and sh["count"] == 1 and sh["aboveStatus"] and sh["glyph"] == "❯ █", sh
    o = out["conOff"]["after"]
    assert out["conOffMs"] is not None and o["state"] == "cl idle" and o["count"] == 1 and o["statusTop"] == i["statusTop"], o
    _in_place("console idle again", out["conOff"]["seen"])
    # at a question: neither line — the question is what he sees
    assert out["conQMs"] is not None and out["conQ"]["after"]["state"] is None and out["conQ"]["after"]["count"] == 0, out["conQ"]
    _in_place("console question", out["conQ"]["seen"])
    # the idle blink (the user 18:06: "the frequency in which a normal dos cursor or any console cursor blinks typically"): the
    # Home tab's green dot and the console's idle cursor, hard on / off, 530 ms each; not while working, not at a question
    for d in (out["dotIdle"], ):
        assert "idle" in d["cls"] and d["anim"] == "ccidle" and d["dur"] == "1.06s" and d["timing"] in ("step-end", "steps(1)", "steps(1, end)") and d["ops"] == ["0", "1"], d
    assert i["anim"] == "ccidle", i
    # Q-1717-PERSONA-BLINK "Sessions only": a persona's chat tab, idle, keeps a steady dot
    assert out["personaDot"] == {"cls": "dot idle", "anim": "none", "op": "1"}, out["personaDot"]
    assert "busy" in out["dotWorking"]["cls"] and out["dotWorking"]["anim"] != "ccidle", out["dotWorking"]
    assert "waiting" in out["dotQ"]["cls"] and out["dotQ"]["anim"] != "ccidle", out["dotQ"]
    # prefers-reduced-motion: a steady dot, a still cursor, a still ✻, still dots
    assert "idle" in out["dotReduced"]["cls"] and out["dotReduced"]["anim"] == "none" and out["dotReduced"]["ops"] == ["1"], out["dotReduced"]
    assert out["conIdleReduced"]["anim"] == "none", out["conIdleReduced"]
    r = out["conReduced"]
    assert r["state"] == "cl busy" and r["anim"] == "none" and r["frames"] == ["✻"], r
    assert out["chatReduced"]["shown"] and out["chatReduced"]["anim"] == ["none"] * 3, out["chatReduced"]
