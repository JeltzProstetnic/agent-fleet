"""CFG-1474 follow-up in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The user 2026-12-12, verbatim:
"aiware uses the browser to preview papers, and i am sure many other projects and agents will open apps and browsers for stuff
occasionally. these should always be opened within AFOS tabs whenever possible, not as separate browser windows on top." Q-1474-TAB:
"The opening session's tab" — the chat widget that shows the session that opened it; when that session's chat is open nowhere, the
primary chat widget. An office document a session hands over (open-file.sh → POST /api/opens) docks in that chat widget's own
document dock (CFG-1469), no longer always in the main chat. LibreOffice is a fake Windows helper here; nothing of his is opened.
Measured by tests/opens_office.check.mjs."""
import json
import os
import shutil
import subprocess

import pytest

from aos import office
from aos.version import TITLE
from test_office import FakeDriver
from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def test_a_document_a_session_opens_docks_in_the_chat_widget_showing_that_session(desk):  # noqa: F811
    app, tmp = desk["app"], desk["tmp"]
    drv, launched = FakeDriver(), []
    drv.windows = {"0x1a": "Angebot.docx - LibreOffice Writer", "0x2b": "Plan.odt - LibreOffice Writer", "0x3c": "Skizze.odg - LibreOffice Draw"}
    app.office = office.Office(drv, launcher=lambda p: launched.append(p) or True, owner_title=TITLE)
    docx, odt, odg = tmp / "Angebot.docx", tmp / "Plan.odt", tmp / "Skizze.odg"
    for f in (docx, odt, odg):
        f.write_bytes(b"PK")
    r = subprocess.run(["node", os.path.join(HERE, "opens_office.check.mjs"), desk["base"], str(docx), str(odt), str(odg)],
                       capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out))
    assert out["errors"] == [], out["errors"]
    assert out["before"]["widget"]["active"] == "alpha" and out["before"]["main"]["docs"] == [], out["before"]
    a = out["answer"]
    assert (a["ok"], a["kind"], a["key"], a["place"]) == (True, "office", "lo-1", "chatw-1"), a
    assert launched[0] == "C:\\temp\\cc-open\\Angebot.docx", launched
    # its button in the widget's tab row, lit; the widget shows it; the main chat has no button of it and keeps its own tab
    land = out["landed"]
    assert land["widget"]["docs"] == ["lo-1*"] and land["widget"]["active"] == "office:lo-1", land
    assert land["widget"]["tabs"] == ["alpha"], "alpha's tab stays in the widget beside the document"
    assert land["main"]["docs"] == [] and not land["main"]["active"].startswith("office:"), land["main"]
    assert out["stored"]["chatw-1"]["active"] == "office:lo-1", out["stored"]
    # its window is placed over the WIDGET's slot (the helper told where), not over the chat's
    s, slot = out["show"], out["after"]["widget"]["slot"]
    assert s and slot and all(abs(s["slot"][k] - slot[k]) <= 1 for k in ("left", "top", "width", "height")), (s, slot)
    assert [c for c in drv.calls if c["cmd"] == "setpos"], "the helper placed the window"
    # a session open nowhere, opening on its own (no words): the primary chat widget — its button there, NOT shown (CFG-1753,
    # Q-1753-BG: "always do it in the background except if told explicitly"): the chat keeps the tab he was in; the widget its own
    b, land2 = out["answer2"], out["landed2"]
    assert (b["ok"], b["key"], b["place"]) == (True, "lo-2", "chat"), b
    assert land2["main"]["docs"] == ["lo-2"] and land2["main"]["active"] == out["active2_before"], (land2["main"], out["active2_before"])
    assert not land2["main"]["active"].startswith("office:"), land2["main"]
    assert land2["widget"]["docs"] == ["lo-1*"], land2["widget"]
    # the widget chosen for it closed before the page took it: the primary chat widget shows it WITH its button, and AFOS's record
    # follows, so the next mirror from the server keeps the button (a document visible without a button is a defect)
    c = out["answer3"]
    assert (c["ok"], c["key"], c["place"]) == (True, "lo-3", "chatw-1"), c
    assert "chatw-1" not in out["closed"], out["closed"]
    for look in (out["landed3"], out["after3"]):
        assert "lo-3*" in look["main"]["docs"] and look["main"]["active"] == "office:lo-3", look["main"]
    assert next(d["place"] for d in out["docs3"] if d["key"] == "lo-3") == "chat", out["docs3"]
