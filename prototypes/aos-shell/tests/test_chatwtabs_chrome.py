"""CFG-1494 follow-up in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The owner's desk after the
release: the old session pane's tab was adopted into chat widget chatw-1, but the desktop's tab list still named it beside another
tab (`{"tabs": [other, it], "active_tab": other}`), so the session showed in the chat's row AND in the widget. Stored exactly so
here (alpha, a live session, for his; waity for the other tab; the browser's pane beside it): the server's first read takes the
held tab off the list, and the page never brings it back into the row as an automatic tab while the widget holds it — not over
the polls, not over a reload. Measured by tests/chatwtabs.check.mjs."""
import json
import os
import shutil
import subprocess
import urllib.request

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
BASE_ORDER = ["projects", "people", "next", "topics", "entertainment"]


def _post(url, obj):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


def test_a_tab_a_chat_widget_holds_never_shows_in_the_chats_row_too(desk):  # noqa: F811
    app, base = desk["app"], desk["base"]
    assert _post(base + "/api/mosaic", {"mode": "columns"}) == {"ok": True}
    assert _post(base + "/api/desktops/tabs", {"tabs": ["waity", "alpha"], "active": "waity"}) == {"ok": True}
    with open(app._dp("learned.json"), encoding="utf-8") as fh:
        learned = json.load(fh)
    learned.update({"__cols__": ["left", "center", "c1", "right"], "__panes__": {"pane-2": {"tab": "web:dock"}},
                    "__chatw__": {"chatw-1": {"tabs": ["alpha"], "active": "alpha", "view": "console"}},
                    "__side__": {"chatw-1": "c1", "pane-2": "right"}, "__order__": BASE_ORDER + ["pane-2", "chatw-1"]})
    with open(app._dp("learned.json"), "w", encoding="utf-8") as fh:
        json.dump(learned, fh)
    r = subprocess.run(["node", os.path.join(HERE, "chatwtabs.check.mjs"), base], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    assert out["errors"] == [] and "fatal" not in out, (out["errors"], out.get("fatal"))
    for name in ("first", "later", "afterPaneGone", "reload"):
        o = out[name]
        assert o["stored"] == ["waity"], (name, o["stored"])
        assert "alpha" not in o["strip"] and "waity" in o["strip"] and "alpha" not in o["hand"], (name, o["strip"], o["hand"])
        assert o["widgets"] == [{"key": "chatw-1", "tabs": ["alpha"], "on": "alpha"}], (name, o["widgets"])
        assert o["active"] == "waity", (name, o["active"])
    assert out["paneGone"] == ["waity"], f"a pane the server adopted, gone from a page's old state: its tab stays the widget's — {out['paneGone']}"
    assert out["reload"]["chatw"] == {"chatw-1": {"tabs": ["alpha"], "active": "alpha", "view": "console"}}, out["reload"]["chatw"]
    # the owner: the tab in the widget "doesn't show the loop symbol", "and also not the context fill symbol" — the widget's session
    # tab carries the marks the chat's row draws, from the same function, and a fleet-state change refreshes them there too
    for m in (out["marks"], out["reload"]["marks"]):
        assert m["widget"] == m["shared"] and "tloop" in m["widget"], m
        assert m["main"] == m["sharedMain"] and "tloop" in m["main"], m
    assert "tcare" in out["marksCare"] and "tloop" in out["marksCare"], out["marksCare"]
