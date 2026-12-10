"""CFG-1323 (UN-129, the DEV 2026-12-06: "while the quesion dialog was waiting, i tried to read text further up on this console, and
every half minute or so the console auto jumped to the end of it and i had to scroll back up. (bug)") in a real headless
Chrome, offline: the "waity" session of the question-card test, with a long log before its open question. Measured by
tests/chatscroll.check.mjs: a full redraw keeps the reader's place; a reader at the end stays at the end."""
import json
import os
import subprocess

import pytest

from test_dialog_round import ROUND, write_round
from test_qcard_chrome import CHROME, HERE, desk  # noqa: F401 — the same offline test server

pytestmark = test_qcard_chrome_mark = pytest.mark.skipif(not os.path.exists(CHROME), reason="full Chrome needed")


@pytest.fixture
def long_desk(desk):  # noqa: F811
    tr = desk["tmp"] / "waity.jsonl"
    before = []
    for i in range(40):   # turns, each a user line and an answer: the chat view shows one bubble per turn
        before += [{"type": "user", "message": {"content": f"go on {i}"}},
                   {"type": "assistant", "message": {"content": [{"type": "text", "text": f"Step {i}: " + "a line to read further up. " * 30}]}}]
    write_round(tr, ROUND, before=before)
    return desk


@pytest.mark.parametrize("layout", ["columns", "mosaic"])   # the DEV's desk is columns: there the redraw empties the column first
@pytest.mark.parametrize("mode", ["chat", "console"])
def test_a_redraw_keeps_the_reader_where_he_reads(long_desk, mode, layout):
    r = subprocess.run(["node", os.path.join(HERE, "chatscroll.check.mjs"), long_desk["base"], mode, layout], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out))
    assert out["errors"] == [], out["errors"]
    assert out["consoleView"] is (mode == "console") and out["layout"] == layout, out
    assert out["scrollable"]["max"] > 2000, f"the log must be long enough to scroll: {out['scrollable']}"
    assert out["readingBefore"]["top"] == 300, out["readingBefore"]
    assert out["readingAfter"]["top"] == 300, f"a redraw moved the reader: {out['readingBefore']} -> {out['readingAfter']}"
    for k in ("load", "loadQuiet", "loadServices", "loadApps", "refreshTab"):
        assert out["after_" + k]["top"] == 300, f"{k} moved the reader from 300 to {out['after_' + k]}"
    assert out["endBefore"]["top"] == out["endBefore"]["max"], out["endBefore"]
    assert out["endAfter"]["top"] == out["endAfter"]["max"], f"a reader at the end must stay at the end: {out['endAfter']}"
