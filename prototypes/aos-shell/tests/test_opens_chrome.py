"""CFG-1474 follow-up in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The user 2026-12-12, verbatim:
"aiware uses the browser to preview papers, and i am sure many other projects and agents will open apps and browsers for stuff
occasionally. these should always be opened within AFOS tabs whenever possible, not as separate browser windows on top." Q-1474-TAB:
"The opening session's tab" — the chat widget that shows the session that opened it (no presentation widget on this desk, CFG-1741);
when that session's chat is open nowhere, the primary chat widget. Since CFG-1507 C3 (Q-1507-RETIRE) an office document a session
hands over (open-file.sh → POST /api/opens) is the embedded office's tab there — its frame from a fake Collabora Online
(tests/fake_editor.py); nothing of his is opened, no LibreOffice is started. Measured by tests/opens_office.check.mjs."""
import json
import os
import re
import shutil
import subprocess

import pytest

import fake_editor
from aos import office
from aos.version import TITLE
from test_office import FakeDriver
from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def test_a_document_a_session_opens_is_an_office_tab_in_the_chat_widget_showing_that_session(desk):  # noqa: F811
    app, tmp = desk["app"], desk["tmp"]
    launched = []
    app.office = office.Office(FakeDriver(), launcher=lambda p: launched.append(p) or True, owner_title=TITLE)   # the retired dock: a spy
    fake = fake_editor.start()
    osrv = fake_editor.embed(app, desk["httpd"], fake)
    docs = tmp / "alpha" / "docs"   # under a project checkout of the registry: a root the embedded office may open
    docs.mkdir()
    docx, odt, odg = docs / "Angebot.docx", docs / "Plan.odt", docs / "Skizze.odg"
    for f in (docx, odt, odg):
        f.write_bytes(b"PK")
    try:
        r = subprocess.run(["node", os.path.join(HERE, "opens_office.check.mjs"), desk["base"], str(docx), str(odt), str(odg)],
                           capture_output=True, text=True, timeout=300)
    finally:
        osrv.shutdown()
        fake.shutdown()
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out)[:6000])
    assert out["errors"] == [], out["errors"]
    assert out["before"]["widget"]["active"] == "alpha" and out["before"]["main"]["docs"] == [], out["before"]
    a = out["answer"]
    assert (a["ok"], a["kind"], a["place"]) == (True, "office", "chatw-1") and re.fullmatch(r"[0-9a-f]{16}", a["key"]), a
    key = a["key"]
    assert launched == [], "the desktop LibreOffice is never started (Q-1507-RETIRE)"
    # its button in the widget's tab row, lit; the widget shows it; the main chat has no button of it and keeps its own tab
    land = out["landed"]
    assert land["widget"]["docs"] == [key + "*"] and land["widget"]["active"] == "office:" + key, land
    assert land["widget"]["tabs"] == ["alpha"], "alpha's tab stays in the widget beside the document"
    assert land["main"]["docs"] == [] and not land["main"]["active"].startswith("office:"), land["main"]
    assert out["stored"]["chatw-1"]["active"] == "office:" + key, out["stored"]
    # the editor's frame: over the WIDGET's slot, in the office listener's origin (never the page's), sandboxed without top navigation
    f, slot = out["loaded"]["frame"], out["loaded"]["widget"]["slot"]
    assert f and slot and f["name"] == "odoc-" + key and all(abs(f["rect"][k] - slot[k]) <= 2 for k in ("left", "top", "width", "height")), (f, slot)
    assert "allow-same-origin" in f["sandbox"] and "allow-scripts" in f["sandbox"] and "allow-top-navigation" not in f["sandbox"], f["sandbox"]
    assert out["officeOrigin"] == f"http://127.0.0.1:{osrv.server_address[1]}" and out["officeOrigin"] != out["pageOrigin"], (out["officeOrigin"], out["pageOrigin"])
    assert out["loaded"]["frames"] == 1
    # the SDK's form post reached the fake editor with the token in the body (its length, never the token itself, is recorded)
    h = out["handshake"]
    assert h and "Host_PostmessageReady" in h["got"] and h["posted"][:2] == ["Frame_Ready", "Document_Loaded"] and int(h["tlen"]) > 20, h
    assert fake.box["tokens"] == [int(h["tlen"])] * 2, "two editors were loaded — this one and the race's; the background tab never loads one until clicked"
    # a session open nowhere, opening on its own (no words): the primary chat widget — its button there, NOT shown (CFG-1753,
    # Q-1753-BG: "always do it in the background except if told explicitly"): the chat keeps the tab he was in; the widget its own
    b, land2 = out["answer2"], out["landed2"]
    assert (b["ok"], b["place"]) == (True, "chat") and b["key"] != key, b
    assert land2["main"]["docs"] == [b["key"]] and land2["main"]["active"] == out["active2_before"], (land2["main"], out["active2_before"])
    assert not land2["main"]["active"].startswith("office:"), land2["main"]
    assert land2["widget"]["docs"] == [key + "*"], land2["widget"]
    # the widget chosen for it closed before the page took it: the primary chat widget shows it WITH its button, and AFOS's record
    # follows (op place), so the next state from the server keeps the button there
    c = out["answer3"]
    assert (c["ok"], c["place"]) == (True, "chatw-1") and c["key"] not in (key, b["key"]), c
    assert "chatw-1" not in out["closed"], out["closed"]
    for look in (out["landed3"], out["after3"]):
        assert c["key"] + "*" in look["main"]["docs"] and look["main"]["active"] == "office:" + c["key"], look["main"]
    assert next(d["place"] for d in out["docs3"] if d["id"] == c["key"]) == "chat", out["docs3"]
    assert [p for p, _ in out["posts"] if p in ("/api/office", "/api/open")] == [], "neither the desktop dock nor the PC's app was asked"
