"""Scratchpads (CFG-1214, UN-087) in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The user 2026-12-03,
verbatim: "curently when you present markdowns or similar stuff to me in notepad, that behavior must be implemented differently in
the agenticos: it becomes a scratchpad feature, a chat tab on the same level as session chat, person chat, mixed chat should be
scratchpad tabs named like the markdown or txt or whatever text file is their persistence layer, but live". Q-087-NOTEPAD "Sync yes":
a save made outside updates the open scratchpad; both changed → merge / fork / overwrite, nothing overwritten silently. Measured by
tests/pad.check.mjs; the files are the test's own under tmp_path."""
import json
import os
import shutil
import subprocess

import pytest

from aos import scratchpad
from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def test_a_text_file_a_session_opens_is_a_live_scratchpad_tab_in_that_sessions_chat_widget(desk):  # noqa: F811
    app, tmp = desk["app"], desk["tmp"]
    notes, other = tmp / "notes.md", tmp / "todo.txt"
    notes.write_text("# Plan\n\nfirst\n", encoding="utf-8")
    other.write_text("- one\n", encoding="utf-8")
    r = subprocess.run(["node", os.path.join(HERE, "pad.check.mjs"), desk["base"], str(notes), str(other)], capture_output=True, text=True, timeout=400)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out)[:6000])
    assert out["errors"] == [], out["errors"]
    assert out["before"]["widget"]["active"] == "alpha" and out["before"]["widget"]["pads"] == [], out["before"]
    # 1. the open is accepted (no TEXT_LATER), kind text, in alpha's widget; the tab is at chat-tab level — in the widget's tab row,
    #    named after the file — and shows the file's text in an editor; alpha's own tab stays beside it
    a, pid = out["answer"], out["answer"]["key"]
    assert (a["ok"], a["kind"], a["place"], a["name"]) == (True, "text", "chatw-1", "notes.md"), a
    land = out["landed"]
    assert land["widget"]["pads"] == [f"{pid}*:notes.md"] and land["widget"]["active"] == f"pad:{pid}" and land["widget"]["tabs"] == ["alpha"], land["widget"]
    assert land["widget"]["view"]["id"] == pid and land["widget"]["view"]["text"] == "# Plan\n\nfirst\n", land["widget"]["view"]
    assert "alpha" in land["widget"]["title"] and str(notes) in land["widget"]["title"] and "have a look at the plan" in land["widget"]["title"], land["widget"]["title"]
    assert land["main"]["pads"] == [] and not land["main"]["active"].startswith("pad:"), land["main"]
    assert land["widget"]["view"]["input"] is False, "no input box under the editor in slice 1"
    # 2. his typing is written to the file; the status says so
    assert out["fileAfterTyping"] == "# Plan\n\nfirst\nsecond, typed in AFOS\n", out["fileAfterTyping"]
    assert out["typed"]["widget"]["view"]["status"] == "saved", out["typed"]["widget"]["view"]
    # Q-1214-SAVE: autosaves are minor versions, his Ctrl+S / Save major ones — the minors before a major go
    assert out["versions0"] == ["opened", "minor"], out["versions0"]
    assert out["versions1"] == ["opened", "major"] and "version 3" in out["major"]["widget"]["view"]["status"], (out["versions1"], out["major"]["widget"]["view"])
    assert out["versions2"] == ["opened", "major", "major"], out["versions2"]
    assert out["fileAfterMajor"] == "# Plan\n\nfirst\nsecond, typed in AFOS\n"
    # 3a. an outside save with nothing unsaved here: the tab shows the new text
    assert out["outside"]["widget"]["view"]["text"].endswith("third, from Notepad\n") and out["outside"]["widget"]["view"]["conflict"] is False, out["outside"]["widget"]["view"]
    assert out["outside"]["widget"]["view"]["status"] == "updated from disk", out["outside"]["widget"]["view"]["status"]
    # 3b. both changed: nothing written, his text stays in the editor, the disk version beside it, three buttons
    c = out["conflict"]["widget"]["view"]
    assert c["conflict"] is True and c["text"].endswith("fourth, typed in AFOS\n") and c["theirs"].endswith("fourth, Notepad again\n"), c
    assert c["buttons"] == ["Merge", "Fork", "Overwrite"], c["buttons"]
    assert out["fileInConflict"].endswith("fourth, Notepad again\n"), "the file keeps the outside version until he decides"
    assert "session" in out["merge"]["widget"]["view"]["note"] and out["fileAfterMerge"] == out["fileInConflict"], out["merge"]["widget"]["view"]
    # fork: his text next to the file as notes.fork-1.md, itself a scratchpad tab in the same widget; the file keeps the disk version
    assert out["forkFile"].endswith("fourth, typed in AFOS\n"), out["forkFile"]
    assert out["fileAfterFork"] == out["fileInConflict"]
    f = out["fork"]["widget"]
    assert len(f["pads"]) == 2 and any(p.endswith("*:notes.fork-1.md") for p in f["pads"]) and f["view"]["conflict"] is False, f
    assert f["view"]["text"].endswith("fourth, typed in AFOS\n"), "the fork's tab, shown, holds his text"
    # overwrite: his text wins
    assert out["fileAfterOverwrite"] == "tab version\n" and out["overwrite"]["widget"]["view"]["conflict"] is False, out["overwrite"]["widget"]["view"]
    # Q-1214-CONFLICT (the user: "if you type above the user, it must scroll up accordingly so that the cursor of the user doesnt scroll
    # away due to your typing and he can type simultaneously with you"): ten lines typed above his caret — his caret is on the same
    # text, the view scrolled down by exactly what grew, and his next keys land at his caret; both reach the file
    ty = out["typing"]
    assert ty["above"] is True and ty["after"]["has"] is True, ty
    assert ty["after"]["caret"] == ty["before"]["caret"] + ty["inserted"] and ty["after"]["atText"] == "line 150", ty
    grew = ty["after"]["sh"] - ty["before"]["sh"]
    assert abs(grew - 10 * ty["before"]["lh"]) <= 2, (grew, ty["before"]["lh"])
    assert ty["before"]["top"] > 0 and abs((ty["after"]["top"] - ty["before"]["top"]) - grew) <= 1, (ty["before"]["top"], ty["after"]["top"], grew)
    assert out["typedOn"] == "line 150 +me" and out["fileAfterTyping2"] is True, (out["typedOn"], out["fileAfterTyping2"])
    # 1b. a session open nowhere: the chat's own row — CFG-1753 (Q-1753-BG): opened on its own, only its button arrives there, unlit,
    #     and the chat keeps the tab he was in; once he asks for it, the same scratchpad is shown
    bg = out["answerBg"]
    assert (bg["ok"], bg["kind"], bg["place"]) == (True, "text", "chat"), bg
    lb = out["landedBg"]["main"]
    assert lb["pads"] == [f"{bg['key']}:todo.txt"] and lb["active"] == out["activeBg"] and lb["view"] is None, (lb, out["activeBg"])
    b = out["answer2"]
    assert b["key"] == bg["key"], (b, bg)
    assert (b["ok"], b["kind"], b["place"]) == (True, "text", "chat"), b
    l2 = out["landed2"]["main"]
    assert l2["pads"] == [f"{b['key']}*:todo.txt"] and l2["active"] == f"pad:{b['key']}" and l2["view"]["text"] == "- one\n", l2
    # 2b. a reload: the buttons and the tabs are back from the server's records
    rl = out["reloaded"]
    assert rl["main"]["active"] == f"pad:{b['key']}" and rl["main"]["view"]["text"] == "- one\n", rl["main"]
    assert rl["widget"]["view"] is not None and len(rl["widget"]["pads"]) == 2, rl["widget"]
    # × closes the scratchpad: its record goes, the file stays
    assert out["closed"]["main"]["pads"] == [] and not out["closed"]["main"]["active"].startswith("pad:"), out["closed"]["main"]
    assert out["fileAfterClose"] == "- one\n" and b["key"] not in out["padsAfterClose"] and pid in out["padsAfterClose"], out["padsAfterClose"]
    # 4. the record names the opening session and its words (slice 2 hands edits to that session's LLM)
    rec = next(p for p in app.pads.view() if p["id"] == pid)
    assert (rec["project"], rec["words"], rec["place"]) == ("alpha", "have a look at the plan", "chatw-1"), rec
    assert scratchpad.is_tab(f"pad:{pid}")
