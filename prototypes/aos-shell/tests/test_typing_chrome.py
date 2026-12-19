"""CFG-1592 in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The user 2026-12-18, verbatim:
"afos bug: when typing into the inputbox frequently the cursor jumps back to the very beginning." Measured by
tests/typing.check.mjs: typing character by character while the page redraws on its own clocks, the chat's input box and a chat
widget's input box stay the same element, keep the focus, every character and the caret at the end, after every character."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
TEXT = "the quick brown fox jumps over the lazy dog, 0123456789"


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_typing_through_redraws_keeps_box_focus_text_and_caret(desk, layout):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "typing.check.mjs"), desk["base"], layout], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    assert out["errors"] == [], out["errors"]
    end = {"same": True, "focused": True, "value": TEXT, "start": len(TEXT), "end": len(TEXT)}
    for box in ("chat", "widget"):
        b = out[box]
        assert b["badCount"] == 0 and b["final"] == end, (box, b["badCount"], b["final"], b["bad"])
        # every key landed on the box with the caret after the text: none on no box, none with the caret at the start
        assert b["keys"] == {"atEnd": len(TEXT), "notEnd": 0, "atStart": 0, "offBox": 0}, (box, b["keys"])
