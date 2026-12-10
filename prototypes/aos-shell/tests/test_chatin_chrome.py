"""CFG-1365 + CFG-1366 in a real headless Chrome, offline, on the question-card test server (test_qcard_chrome's desk: waity
waits at a 4-question round, the Coordinator idle). Measured by tests/chatin.check.mjs: the card's text field keeps its node,
focus, caret and text through every poll and redraw ("/" included), a failed send keeps the text with its error and rescues it
into the session's input box when the question goes; a sent line waits visibly above the input box until the transcript shows
it, a refused one stays with its reason and "send again"."""
import json
import os
import subprocess

from test_qcard_chrome import desk, pytestmark  # noqa: F401 — the fixture and the Chrome skip, shared

HERE = os.path.dirname(os.path.abspath(__file__))
TEXT = "beside the tab and/or below it, please"
OWN = TEXT + " — typed in its tab too"


def test_the_card_keeps_focus_and_text_and_sent_lines_wait_visibly(desk):
    r = subprocess.run(["node", os.path.join(HERE, "chatin.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    assert out["errors"] == [], out["errors"]
    # the DEV 2026-12-08: "the text 'Tell <the Coordinator> what you want the screen to look like' is BS, it should state something like Tell
    # your Agent Fleet team what you need" — no persona name, no layout promise (chat lines are never layout commands, CFG-1367)
    assert out["placeholder"] == "Tell your Agent Fleet team what you need", out["placeholder"]
    # CFG-1365: typing through polls, redraws and a "/" — the same field, focused, every character, the caret at the end
    want = {"same": True, "focused": True, "caretAtEnd": True}
    p = out["pinned"]
    assert {k: p[k] for k in want} == want and p["value"] == TEXT and p["chatIn"] == "", p
    o = out["ownTab"]
    assert {k: o[k] for k in want} == want and o["value"] == OWN, o
    # a send that fails: the error shows, the text stays; the body is the typed answer, never a chat
    assert out["failed"]["err"].startswith("Not sent:") and out["failed"]["value"] == OWN, out["failed"]
    assert len(out["posted"]) == 1 and out["posted"][0]["answers"][3]["text"] == OWN and "chat" not in out["posted"][0], out["posted"]
    # … and when the question goes, the text is in waity's input box with a note, not lost
    rs = out["rescued"]
    assert rs["card"] is False and rs["draft"] == OWN and rs["input"] == OWN and rs["note"], rs
    # CFG-1366 + CFG-1375: the line waits above the input box — sending…, then queued while the session works, gone once
    # it arrived; the input empties the moment the entry appears (CFG-1375), not when the server accepts it
    assert out["qSending"] == {"items": [{"text": "first line to the team", "state": "sending…", "again": False}], "above": True, "inLog": 0,
                               "input": ""}, out["qSending"]
    assert out["qBusy"]["items"] == [{"text": "first line to the team", "state": "queued (session busy)", "again": False}] and out["qBusy"]["input"] == "", out["qBusy"]
    assert out["qArrived"]["items"] == [], out["qArrived"]
    # refused: the reason and "send again", the queue entry owns the text (CFG-1375), the input stays empty
    ref = [{"text": "second line", "state": "waits for your answer", "again": True}]
    assert out["qRefused"]["items"] == ref and out["qRefusedKept"]["items"] == ref and out["qRefused"]["input"] == "", (out["qRefused"], out["qRefusedKept"])
    assert out["qAgain"]["items"] == [{"text": "second line", "state": "queued (session busy)", "again": False}] and out["qAgain"]["input"] == "", out["qAgain"]
    assert out["qDone"]["items"] == [], out["qDone"]
    # a failure inside AFOS (500) and a failed request: the line stays in the queue entry (CFG-1375), the input stays empty;
    # "send again" retries from the entry; accepted, all good
    t3 = lambda state, again: [{"text": "third line", "state": state, "again": again}]  # noqa: E731
    assert out["q500"]["items"] == t3("AFOS could not handle the line (RuntimeError) — it was not sent", True) and out["q500"]["input"] == "", out["q500"]
    assert out["qNet"]["items"] == t3("AFOS did not answer — the line was not sent", True) and out["qNet"]["input"] == "", out["qNet"]
    assert out["qThirdOk"]["items"] == t3("queued (session busy)", False) and out["qThirdOk"]["input"] == "", out["qThirdOk"]
    assert out["qThirdArrived"]["items"] == [], out["qThirdArrived"]
    # the console view: the same queue above the same input box, the input empties at once (CFG-1375)
    assert out["qConSending"]["items"] == [{"text": "console line", "state": "sending…", "again": False}] and out["qConSending"]["input"] == "", out["qConSending"]
    assert out["qConArrived"]["items"] == [] and out["qConArrived"]["input"] == "", out["qConArrived"]
    assert out["chats"] == ["first line to the team", "second line", "second line", "third line", "third line", "third line", "console line"], out["chats"]
    # CFG-1368: a selection in the console survives overlapping polls, a changed state and new lines — same node, same
    # offsets, same text; every entry once; the partial entry updated where it stood. CFG-1369: the notice is dim and labelled
    b, a = out["conBefore"], out["conAfter"]
    assert b["text"] == "long reply" and b["marked"] and b["key"] == "c2", b
    assert a["text"] == b["text"] and a["marked"] and a["key"] == "c2" and a["offsets"] == b["offsets"], (b, a)
    assert a["dupes"] == [] and a["keys"] == ["c1", "c2", "c3", "p1", "c4", "c5", "arr0"], a["keys"]
    assert "partial, now complete" in a["p1"], a["p1"]
    assert "notice" in a["notice"]["cls"] and "user" not in a["notice"]["cls"] and a["notice"]["label"] == "background task", a["notice"]
