""""+" › Scratchpad (CFG-1713, UN-087) in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The user
2026-12-23: "the chat plus menu has an item alerady, which should bring up an empty scratchpad"; Q-1713-FILE: "if opened by or
fromwithin a session then in the sesions project, else" ~/scratchpads, dated, renamed when it gets a title. Measured by
tests/padnew.check.mjs; home and alpha's project are the test's own folders under tmp_path."""
import json
import os
import re
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
DATED = re.compile(r"^\d{4}-\d{2}-\d{2}-\d{4}(-\d+)?\.md$")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def test_plus_scratchpad_opens_an_empty_tab_right_there_and_saves_into_the_sessions_project_or_home(desk):  # noqa: F811
    app, tmp = desk["app"], desk["tmp"]
    r = subprocess.run(["node", os.path.join(HERE, "padnew.check.mjs"), desk["base"], str(tmp), str(tmp / "alpha")],
                       capture_output=True, text=True, timeout=400)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out)[:6000])
    assert out["errors"] == [], out["errors"]
    assert "newtab-scratchpad" not in out["nyiInMenu"], "the placeholder is gone for this item"
    # Home (the coordinator's tab): the tab in the chat, empty, the caret in it; the file in ~/scratchpads, dated
    assert out["homeTab"] == "cfg-agent-fleet"
    h = out["home"]
    assert h["view"] and h["view"]["text"] == "" and h["view"]["focused"] is True, h
    assert len(h["pads"]) == 1 and h["pads"][0].startswith("*") and DATED.match(h["pads"][0][1:]), h["pads"]
    assert out["homeFiles"] == {h["pads"][0][1:]: "home note\n"}, out["homeFiles"]
    assert not (tmp / "cfg-agent-fleet" / "scratchpads").exists(), "Home is not the coordinator's repo"
    # a chat widget showing alpha: the tab in that widget (not the chat), the file in alpha's project, alpha the pad's project
    w = out["widget"]
    assert w["view"] and w["view"]["text"] == "" and w["view"]["focused"] is True and len(w["pads"]) == 1 and DATED.match(w["pads"][0][1:]), w
    assert w["view"]["who"] == "new in alpha", w["view"]
    assert len(out["mainAfter"]["pads"]) == 1, "the widget's scratchpad is not in the chat's row"
    assert out["alphaFiles"] == {w["pads"][0][1:]: "alpha note\n"}, out["alphaFiles"]
    rec = next(p for p in app.pads.view() if p["id"] == w["view"]["id"])
    assert (rec["project"], rec["place"], rec["made"]) == ("alpha", "chatw-1", True), rec
    # a title renames the file in its folder; the text stays; his next keys reach the renamed file
    assert out["renamed"]["pads"] == ["*plan-monday.md"] and out["renamed"]["view"]["name"] == "plan-monday.md", out["renamed"]
    assert out["alphaFilesRenamed"] == {"plan-monday.md": "alpha note\n"}, out["alphaFilesRenamed"]
    assert out["alphaFilesAfter"] == {"plan-monday.md": "alpha note\nmore\n"}, out["alphaFilesAfter"]
