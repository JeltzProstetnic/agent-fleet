"""CFG-1371 in a real headless Chrome, offline, on the question-card test server (test_qcard_chrome's desk): the chat VIEW keeps
a text selection through the page's polls, as the console view does since CFG-1368 — the chat view used to redraw every entry on
each refresh, so a selection there broke and nothing could be copied. Measured by tests/chatsel.check.mjs: a selection in a
reply survives overlapping refreshes that bring new lines, a finished reply and a repeated entry (the same text node, offsets and
text); unchanged entries keep their nodes, the changed one is replaced where it stood, new ones are appended, a key seen twice
is drawn once; the same in a pane's log and in a persona's own chat."""
import json
import os
import subprocess

from test_qcard_chrome import desk, pytestmark  # noqa: F401 — the fixture and the Chrome skip, shared

HERE = os.path.dirname(os.path.abspath(__file__))
OLD = "user@2026-12-09T08:02:00Z#1"   # the line from an old server, without an id: keyed by its role and time


def test_a_selection_in_the_chat_view_survives_refreshes_with_new_lines(desk):
    r = subprocess.run(["node", os.path.join(HERE, "chatsel.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    assert out["errors"] == [], out["errors"]
    b, a = out["before"], out["after"]
    assert b["text"] == "long reply" and b["sameNode"], b
    assert b["keys"] == ["user:u1", "assistant:a2", "answers:toolu_q1", OLD, "assistant:a5"] and b["working"] == 1, b
    # the selection: the same text node, the same offsets, the same text, after overlapping polls with new lines
    assert a["text"] == "long reply" and a["sameNode"] and a["offsets"] == b["offsets"], (b, a)
    # every entry once, in order; the unchanged ones kept their nodes; the finished reply was replaced where it stood
    assert a["keys"] == ["user:u1", "assistant:a2", "answers:toolu_q1", OLD, "assistant:a5", "user:u6", "assistant:a7", "user:u8"], a["keys"]
    assert a["dupes"] == [] and a["kept"] == ["user:u1", "assistant:a2", "answers:toolu_q1", OLD], a["kept"]
    assert a["texts"]["assistant:a5"] == "partial, now complete" and a["working"] == 0, a
    # a pane's log (CFG-1373) keeps its nodes the same way
    p = out["pane"]
    assert p["keys"] == a["keys"] + ["assistant:a9"] and p["kept"] == a["keys"], p
    # a persona's own chat: no ids from her store, keyed by role and time — the selection in her answer survives too
    hb, ha = out["herBefore"], out["herAfter"]
    assert out["herKey"] == "assistant@1765267203.25#1" and hb["text"] == "warm answer" and hb["sameNode"], (out["herKey"], hb)
    assert ha["text"] == "warm answer" and ha["sameNode"] and ha["offsets"] == hb["offsets"], (hb, ha)
    assert ha["keys"] == hb["keys"] + ["user@1765267300.75#1", "assistant@1765267302.5#1"] and ha["kept"] == hb["keys"] and ha["dupes"] == [], ha
