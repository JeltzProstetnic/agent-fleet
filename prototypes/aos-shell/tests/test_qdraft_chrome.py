"""CFG-1746 in a real headless Chrome, offline, on the question-card test server (test_qcard_chrome's desk: waity waits at a
4-question round, the Coordinator idle). The user: "never close a question box with unsent text in it; keep a draft of typed text
across a box closing". Measured by tests/qdraft.check.mjs: when the question goes for whatever reason while the card holds typed
but unsent text (a question's text field, the "Chat about this" line), that text is appended to the session's input-box draft —
in its own tab, and from the pinned card in another tab — with a toast and a note; nothing is ever posted for him."""
import json
import os
import subprocess

from test_qcard_chrome import desk, pytestmark  # noqa: F401 — the fixture and the Chrome skip, shared

HERE = os.path.dirname(os.path.abspath(__file__))


def test_unsent_card_text_goes_to_the_input_box_when_the_question_closes(desk):
    r = subprocess.run(["node", os.path.join(HERE, "qdraft.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:4000])
    assert out["errors"] == [], out["errors"]
    # before the question goes: the card is up, the input box holds his draft only
    assert out["before"]["card"] is True and out["before"]["input"] == "keep this draft", out["before"]
    # A: the question went while the card held unsent text — the card is gone, the text sits behind his draft in waity's input
    # box (the field's text, then the chat line), the toast and a note say so
    a = out["ownTab"]
    assert a["card"] is False, a
    assert a["input"] == "keep this draft typed into the card, unsent and a chat line", a["input"]
    assert a["draft"] == a["input"], a
    assert a["toast"] and "closed" in a["toast"] and "input box" in a["toast"], a["toast"]
    assert any("input box below" in n for n in a["notes"]), a["notes"]
    # B: the pinned card in the Coordinator's tab — the question goes while waity is not the active tab: the text joins waity's
    # draft (not the Coordinator's input box), and the Coordinator's tab gets the note naming waity's input box
    assert out["pinnedBack"]["pinned"] is True and out["pinnedBack"]["input"] == "", out["pinnedBack"]
    b = out["pinned"]
    assert b["pinned"] is False and b["input"] == "", b
    assert b["draft"] == "keep this draft typed into the card, unsent and a chat line pinned text, unsent", b["draft"]
    assert b["toast"] and "waity's input box" in b["toast"], b["toast"]
    assert any("waity's input box" in n for n in b["notes"]), b["notes"]
    # nothing was ever sent for him
    assert out["posted"] == [], out["posted"]
