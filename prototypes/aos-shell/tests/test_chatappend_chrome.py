"""CFG-1323 reopened (the user 2026-12-11, verbatim: "also the console is jumping position a bit again when new text is appended,
which is annoying when i scrol up to read sth") in a real headless Chrome, offline: the "waity" session of the question-card
test server with a long transcript — longer than the window the server sends (the chat view's last 60 entries, the console's
last 200) — read near the top while new turns are appended. After the 4-s refresh, a full redraw and the 60-s state check, the
first visible line is the same line at the same offset from the log's top edge (to the pixel); a reader at the end stays at
the end. Chat and console view, Columns and Mosaic, the chat widget and a pane. Measured by tests/chatappend.check.mjs."""
import json
import os
import subprocess

import pytest

from test_qcard_chrome import CHROME, HERE, desk  # noqa: F401 — the same offline test server

pytestmark = pytest.mark.skipif(not os.path.exists(CHROME), reason="full Chrome needed")
STEPS = ("refresh", "render", "loadQuiet", "refresh2")


@pytest.fixture
def long_desk(desk):  # noqa: F811
    rows = []
    for i in range(130):   # 260 entries: past the console's 200 and the chat's 60
        ts = f"2026-12-11T10:{i // 60:02d}:{i % 60:02d}Z"
        rows += [{"type": "user", "uuid": f"u-{i}", "timestamp": ts, "message": {"content": f"go on {i}"}},
                 {"type": "assistant", "uuid": f"a-{i}", "timestamp": ts,
                  "message": {"content": [{"type": "text", "text": f"Step {i}: " + "a line to read further up. " * 30}]}}]
    tr = desk["tmp"] / "waity.jsonl"
    tr.write_text("\n".join(json.dumps(r) for r in rows) + "\n")
    (desk["tmp"] / ".afd-msgs" / ".ask" / "waity.json").unlink(missing_ok=True)   # no question in this transcript: no hook holds one (CFG-1503)
    return dict(desk, tr=tr)


@pytest.mark.parametrize("target", ["chat", "pane", "chatw"])   # pane: the tab dragged out (a chat widget since CFG-1494); chatw: the picker's chat widget (CFG-1455)
@pytest.mark.parametrize("layout", ["columns", "mosaic"])
@pytest.mark.parametrize("mode", ["chat", "console"])
def test_the_line_he_reads_does_not_move_when_text_is_appended(long_desk, mode, layout, target):
    r = subprocess.run(["node", os.path.join(HERE, "chatappend.check.mjs"), long_desk["base"], str(long_desk["tr"]), mode, layout, target],
                       capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    assert out["layoutNow"] == layout, out
    a = out["reading"]
    assert a and a["console"] is (mode == "console") and a["max"] > 2000, f"the log must be long enough to scroll: {a}"
    for k in STEPS:
        b = out[k]
        moved = round(b["off"] - a["off"], 2) if b and b["key"] == a["key"] else None
        print(f"{k}: first line {b and b['key']} (was {a['key']}), moved {moved} px")
        assert b and b["key"] == a["key"] and b["text"] == a["text"], f"{k}: another first line: {a} -> {b}"
        assert abs(b["off"] - a["off"]) < 0.5, f"{k}: the line he reads moved {b['off'] - a['off']:.2f} px: {a} -> {b}"
    e = out["end"]
    assert abs(e["top"] - e["max"]) <= 1, f"a reader at the end must stay at the end: {e}"
