"""CFG-1715 (Q-1715-DOCOPEN "Becomes a tab beside it", the owner's AFK default) with the embedded office (CFG-1507 C3, Q-1507-RETIRE)
in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server; Collabora Online is a fake (tests/fake_editor.py).
A document opens in the presentation widget while it is a browser widget showing a website: the widget becomes a chat widget in
its place, the website stays one of its tabs, and the document is the embedded office's tab there, the one shown, its frame over
the widget. A second document the session opens on its own is a button only (CFG-1753). The widget's "+" › Office document › Writer
asks the name and folder first (Q-1507-NAME, default the project's docs/); Escape makes nothing; a name makes the file and shows
its tab there. Measured by tests/docopen.check.mjs."""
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


def test_a_document_in_the_browser_presentation_widget_is_an_office_tab_beside_its_website(desk):  # noqa: F811
    app, tmp = desk["app"], desk["tmp"]
    launched = []
    app.office = office.Office(FakeDriver(), launcher=lambda p: launched.append(p) or True, owner_title=TITLE)   # the retired dock: a spy
    fake = fake_editor.start()
    osrv = fake_editor.embed(app, desk["httpd"], fake)
    docs = tmp / "alpha" / "docs"
    docs.mkdir()
    docx, docx2 = docs / "Angebot.docx", docs / "Plan.odt"
    docx.write_bytes(b"PK")
    docx2.write_bytes(b"PK")
    try:
        r = subprocess.run(["node", os.path.join(HERE, "docopen.check.mjs"), desk["base"], str(docx), str(docx2)], capture_output=True, text=True, timeout=300)
    finally:
        osrv.shutdown()
        fake.shutdown()
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out)[:6000])
    assert out["errors"] == [], out["errors"]
    assert out["addBrowser"] == {"ok": True, "id": "pane-1"} and out["park"]["ok"] is True, (out["addBrowser"], out["park"])
    assert out["before"]["sites"] == ["a.example"], out["before"]
    a = out["answer"]
    assert (a["ok"], a["kind"], a["place"]) == (True, "office", "chatw-1") and re.fullmatch(r"[0-9a-f]{16}", a["key"]), a
    key = a["key"]
    after = out["after"]
    assert out["browserGone"] is True and out["stored"]["panes"] == {}, out["stored"]
    assert after["sites"] == ["a.example"], "the website is still a tab of the widget"
    assert after["docs"] == [key + "*"] and after["active"] == "office:" + key, "the document is a new tab, the one shown"
    assert after["frame"] and after["frame"]["name"] == "odoc-" + key and all(abs(after["frame"]["rect"][k] - after["slot"][k]) <= 2 for k in ("left", "top", "width", "height")), after
    assert abs(after["left"] - out["before"]["left"]) <= 4 and abs(after["width"] - out["before"]["width"]) <= 4, (out["before"], after)
    assert out["stored"]["roles"] == {"presentation": "chatw-1"}, "it is still the presentation widget"
    assert out["stored"]["office"] == [[key, "chatw-1"]]
    # the quiet one: its button beside the first, the first stays shown, a notice says it arrived (CFG-1753)
    b, quiet = out["answer2"], out["quiet"]
    assert (b["ok"], b["place"]) == (True, "chatw-1") and b["key"] != key, b
    assert quiet["docs"] == [key + "*", b["key"]] and quiet["active"] == "office:" + key, quiet
    assert out["toast"] and "arrived as a tab" in out["toast"], out["toast"]
    # Q-1507-NAME: the dialog, the default folder (the coordinator's project: the widget shows no session), Escape, then the file
    d = out["dialog"]
    assert d and d["title"] == "New Writer document" and d["name"] == "" and d["folder"] == str(tmp / "cfg-agent-fleet" / "docs") and d["focused"], d
    assert out["escaped"] == {"dialog": True, "news": 0, "docs": 2}, "Escape: nothing made, nothing changed"
    made = out["made"]
    new_key = next(x[:-1] for x in made["docs"] if x.endswith("*"))
    assert new_key not in (key, b["key"]) and made["active"] == "office:" + new_key and len(made["docs"]) == 3, made
    assert (tmp / "cfg-agent-fleet" / "docs" / "Brief an Müller.docx").is_file()
    assert [n for n in out["news"] if n.get("name")] == [{"op": "new", "kind": "writer", "name": "Brief an Müller", "folder": str(tmp / "cfg-agent-fleet" / "docs"),
                                                         "project": "cfg-agent-fleet", "place": "chatw-1"}], out["news"]
    assert ("Brief an Müller.docx", "chatw-1") in [tuple(x) for x in out["stateAfter"]], out["stateAfter"]
    assert out["officePosts"] == 0 and launched == [], "the desktop dock was never asked (Q-1507-RETIRE)"
    # C3 review finding 1: in a BROWSER widget a taken name (409) asks again, and the retry lands in the widget converted ONCE
    assert out["addBrowser2"]["ok"] is True, out["addBrowser2"]
    assert out["taken"], "the dialog says the name is taken"
    rt = out["retry"]
    assert rt["chatw"] and rt["tochats"] == 1 and rt["browserGone"] is True, rt
    assert [n for n, _ in rt["news"]] == [None, "Brief an Müller", "Brief an Müller 2"] and {p for n, p in rt["news"] if n} == {rt["chatw"]}, rt["news"]
    assert (tmp / "cfg-agent-fleet" / "docs" / "Brief an Müller 2.docx").is_file()
    assert rt["view"]["docs"] and rt["view"]["active"].startswith("office:"), rt["view"]
    assert not (rt["toast"] and "no browser widget" in rt["toast"]), rt["toast"]
