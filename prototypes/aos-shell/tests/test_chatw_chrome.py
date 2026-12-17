"""CFG-1455 (UN-045) in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The user 2026-12-11, verbatim:
"strictly i dont need a mirror of the coordinator, i need a mirror of the chat widget, so i can have two consoles ore chats of
different projects side by side"; "it is nice that it supports mirroring the coordinator chat, but this should be an exception
with a warning: are you sure you want to open \"project xy\" in a second window? it is already open in \"position\", tab nr. x.";
"the widget type should not be chat (coordinator) but just \"Chat\" and it should be the first in the list"; "coordinator mirroring
is buggy. questions go to the secondary mirror even when the primary is focused. lets keep that experimental, non dupliocated
sessions are more important." Measured by tests/chatw.check.mjs on the Columns desk and on the mosaic. Screenshots land where
the caller says (CFG1455_SHOTS, default the repository's gitignored tmp/)."""
import json
import os
import re
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SHOTS = os.path.abspath(os.environ.get("CFG1455_SHOTS") or os.path.join(HERE, "..", "..", "..", "tmp"))
Q = r'^Are you sure you want to open "{t}" in a second window\? It is already open in {where} \(column (\d) of (\d)(, row \d of \d)?\), tab nr\. (\d+)\.$'


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_a_second_chat_widget_beside_the_chat(desk, layout):  # noqa: F811
    os.makedirs(SHOTS, exist_ok=True)
    r = subprocess.run(["node", os.path.join(HERE, "chatw.check.mjs"), desk["base"], layout, SHOTS], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:12000])
    assert out["errors"] == [], out["errors"]
    coord = "cfg-agent-fleet"
    # the picker: "Chat" first, named just so — no "Chat (Coordinator)"
    assert out["picker"][0] == "Chat" and not any("Coordinator" in p for p in out["picker"]), out["picker"]
    c = out["created"]
    w, m = c["widget"], c["main"]
    assert w and w["title"] == "Chat 2" and w["tabs"] == [] and w["add"] and w["empty"], w
    # its own chat | console switch (Q-1455-B1), starting as the chat's is when it was made
    assert c["stored"] == {"chatw-1": {"tabs": [], "active": None, "view": "chat"}} and c["empty"] == [], c
    assert m["rect"] == out["mainBefore"]["rect"] or layout == "mosaic", f"the chat stays where it was: {out['mainBefore']['rect']} -> {m['rect']}"
    assert m["strip"][0] == coord, m
    assert w["rect"]["x"] + w["rect"]["w"] <= m["rect"]["x"] or m["rect"]["x"] + m["rect"]["w"] <= w["rect"]["x"], f"side by side: {w['rect']} {m['rect']}"
    # a session that came by itself into the chat's row opens here without a question, and leaves that row
    a = out["alpha"]
    assert a["dialog"] is None and a["widget"]["tabs"] == ["alpha"] and a["widget"]["on"] == "alpha", a
    assert "on it" in a["widget"]["log"] and a["widget"]["input"] and "alpha" not in a["main"]["strip"], a
    assert len(out["sent"]) == 1 and out["sent"][0]["url"] == "/api/session/alpha/send", out["sent"]
    assert "Chat 2" in out["sent"][0]["body"]["ui"]["typed"], out["sent"][0]["body"]["ui"]
    wt = out["waity"]
    assert wt["widget"]["tabs"] == ["alpha", "waity"] and wt["widget"]["on"] == "waity" and wt["widget"]["card"], wt
    assert not any(t.startswith("waity asks") for t in wt["pinned"]), f"its card is in the widget, not pinned over the chat: {wt['pinned']}"
    assert out["tabClick"] == {"on": "alpha", "focus": True}, out["tabClick"]
    t = out["tile"]
    assert t["dialog"] is None and t["widget"]["on"] == "alpha" and t["main"]["active"] == coord and "alpha" not in t["main"]["strip"], t
    # the exception, with the warning in the user's words; No keeps it as it was, Yes opens it here too
    d = out["dupNo"]
    mm = re.match(Q.format(t="waity2", where="the main chat"), d["dialog"]["text"]) if d["dialog"] else None
    assert mm and d["dialog"]["yes"] and d["dialog"]["no"], d
    assert int(mm.group(4)) == d["main"]["strip"].index("waity2") + 1, (d["dialog"]["text"], d["main"]["strip"])
    if layout == "columns":
        assert (mm.group(1), mm.group(2)) == ("2", "4"), d["dialog"]["text"]
    assert d["after"]["dialog"] is None and "waity2" not in d["after"]["widget"]["tabs"], d["after"]
    y = out["dupYes"]
    assert y["widget"]["tabs"] == ["alpha", "waity", "waity2"] and y["widget"]["on"] == "waity2" and "waity2" in y["main"]["strip"], y
    # CFG-1494: the widget's session tab carries the row's live marks (loop ↻▾, the context ring, the ?), from the same function
    assert y["marks"]["widget"] == y["marks"]["main"] and "tloop" in y["marks"]["widget"], y["marks"]
    h = out["dupHome"]
    assert h and re.match(Q.format(t=coord, where="the main chat"), h["text"]) and h["text"].endswith("tab nr. 1."), h
    b = out["dupBack"]
    assert b and re.match(Q.format(t="alpha", where="Chat 2"), b["text"]) and b["text"].endswith("tab nr. 1."), b
    # the question card of a session shown twice: only in the copy he worked in last
    cm, cw = out["cardMain"], out["cardWidget"]
    assert cm["main"]["card"] and not cm["widget"]["card"] and "main chat" in (cm["widget"]["cardNote"] or ""), cm
    assert cw["widget"]["card"] and not cw["main"]["card"] and "Chat 2" in (cw["main"]["cardNote"] or ""), cw
    # a reload brings it back as it was
    rl = out["reload"]
    assert rl["widget"]["tabs"] == ["alpha", "waity", "waity2"] and rl["widget"]["on"] == "alpha" and "on it" in rl["widget"]["log"], rl
    assert rl["stored"] == {"chatw-1": {"tabs": ["alpha", "waity", "waity2"], "active": "alpha", "view": "chat"}}, rl["stored"]
    # Q-1455-B1 "Switch per widget": the widget's console leaves the chat in its chat view, its gear is the console's, the chat's is
    # not; kept with the widget over a reload
    o = out["ownSwitch"]
    print("own switch:", {"widget": (o["widget"]["console"], o["widget"]["seg"]), "main": (o["main"]["console"], o["mainSeg"]), "gears": o["gears"]})
    assert o["widget"]["console"] and o["widget"]["seg"] == ["chat", "console*"], o["widget"]
    assert o["main"]["console"] is False and o["mainSeg"] == ["chat*", "console"], (o["main"], o["mainSeg"])
    assert o["stored"]["chatw-1"]["view"] == "console" and o["gears"] == {"widget": True, "main": False}, (o["stored"], o["gears"])
    rr = out["ownSwitchReload"]
    assert rr["widget"]["console"] and rr["main"]["console"] is False and rr["mainSeg"] == ["chat*", "console"], rr
    cs = out["consoles"]   # two consoles side by side: the chat's own switch too
    assert cs["widget"]["console"] and cs["main"]["console"] and cs["widget"]["seg"] == ["chat", "console*"], cs
    mb = out["mainBackToChat"]   # the chat back to its chat view: the widget's console stays
    assert mb["main"]["console"] is False and mb["widget"]["console"] and mb["widget"]["seg"] == ["chat", "console*"], mb
    st = out["sameTwoViews"]   # one session in both: each keeps its own view through the polls
    print("same session, two views:", {"widget": (st["widget"]["logTab"], st["widget"]["console"]), "main": (st["main"]["active"], st["main"]["console"])})
    assert st["widget"]["logTab"] == "waity2" and st["widget"]["console"], st["widget"]
    assert st["main"]["active"] == "waity2" and st["main"]["console"] is False, st["main"]
    ws = out["website"]   # a website in the widget: posted for this place, its button and its slot in the widget, none in the chat
    assert [p["place"] for p in ws["posted"]] == ["chatw-1"] and ws["posted"][0]["blank"] is True, ws["posted"]
    assert ws["widget"]["sites"] == ["chatw-1"] and ws["widget"]["slot"] and ws["mainSites"] == 0, ws
    # its ✕ closes like a tab's × (CFG-1494, Q-1494-X "Ask + end, like a tab"): one question for its three live sessions; No keeps
    # everything; Yes ends them and closes the widget, no tab goes back into the chat's row
    xa = out["xAsk"]
    assert xa["dialog"] and xa["dialog"]["text"] == "Do you want to end these 3 sessions?" and xa["dialog"]["yes"] and xa["dialog"]["no"], xa["dialog"]
    xn = out["xNo"]
    assert xn["dialog"] is None and xn["widget"] and xn["widget"]["tabs"] == ["alpha", "waity", "waity2"] and xn["ended"] == [] and "chatw-1" in xn["stored"], xn
    cl = out["closed"]
    assert sorted(cl["ended"]) == ["/api/session/alpha/end", "/api/session/waity/end", "/api/session/waity2/end"], cl["ended"]
    assert cl["widget"] is None and cl["stored"] == {} and cl["empty"] >= 1 and cl["dialog"] is None, cl
    assert cl["main"]["strip"][0] == coord and "alpha" not in cl["main"]["strip"] and "waity" not in cl["main"]["strip"], cl["main"]   # waity2 was the chat's own hand tab already
