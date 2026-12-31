"""CFG-1715 (Q-1715-DOCOPEN "Becomes a tab beside it", the owner's AFK default) in a real headless Chrome, offline, on
tests/test_qpin_chrome.py's test server; LibreOffice is a fake Windows helper. A document opens in the presentation widget while it
is a browser widget showing a website: the widget becomes a chat widget in its place, the website stays one of its tabs, and the
document is a new tab there, the one shown. Measured by tests/docopen.check.mjs."""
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


def test_a_document_in_the_browser_presentation_widget_is_a_tab_beside_its_website(desk):  # noqa: F811
    app, tmp = desk["app"], desk["tmp"]
    drv = FakeDriver()
    drv.windows = {"0x1a": "Angebot.docx - LibreOffice Writer"}
    app.office = office.Office(drv, launcher=lambda p: True, owner_title=TITLE)
    docx = tmp / "Angebot.docx"
    docx.write_bytes(b"PK")
    r = subprocess.run(["node", os.path.join(HERE, "docopen.check.mjs"), desk["base"], str(docx)], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out))
    assert out["errors"] == [], out["errors"]
    assert out["addBrowser"] == {"ok": True, "id": "pane-1"} and out["park"]["ok"] is True, (out["addBrowser"], out["park"])
    assert out["before"]["sites"] == ["a.example"], out["before"]
    a = out["answer"]
    assert (a["ok"], a["kind"], a["key"], a["place"]) == (True, "office", "lo-1", "chatw-1"), a
    after = out["after"]
    assert out["browserGone"] is True and out["stored"]["panes"] == {}, out["stored"]
    assert after["sites"] == ["a.example"], "the website is still a tab of the widget"
    assert after["docs"] == ["lo-1*"] and after["active"] == "office:lo-1", "the document is a new tab, the one shown"
    assert abs(after["left"] - out["before"]["left"]) <= 4 and abs(after["width"] - out["before"]["width"]) <= 4, (out["before"], after)
    assert out["stored"]["roles"] == {"presentation": "chatw-1"}, "it is still the presentation widget"
