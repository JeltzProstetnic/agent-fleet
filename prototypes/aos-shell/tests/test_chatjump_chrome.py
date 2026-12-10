"""CFG-1372 in a real headless Chrome, offline, on tests/test_chathead_chrome.py's test server (his bookmarks bar from a fixture
Bookmarks file). The DEV 2026-12-08 verbatim: "hovering over the coordinator title area uncovering the favorites link makes the
chat ui jump due to a few pixels height difference. use the upper of the two values to make this go away." Measured by
tests/chatjump.check.mjs in Columns (the DEV's desk) and the mosaic: the header keeps one height — the taller one, the bookmarks
bar's — before, while and after hovering, so the chat below it (tab row, log, input bar) never moves. The screenshot of the
hovered chat lands in $CFG1372_SHOTS (default /tmp/claude-1000)."""
import json
import os
import shutil
import subprocess

import pytest

from test_chathead_chrome import CHROME, afos  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SHOTS = os.environ.get("CFG1372_SHOTS", "/tmp/claude-1000")


@pytest.mark.parametrize("layout", ["columns", "mosaic"])
def test_hovering_the_chat_header_does_not_move_the_chat(afos, layout):  # noqa: F811
    base, _site = afos
    os.makedirs(SHOTS, exist_ok=True)
    shot = os.path.join(SHOTS, f"cfg1372-chat-header-hover-{layout}.png")
    r = subprocess.run(["node", os.path.join(HERE, "chatjump.check.mjs"), base, layout, shot], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    b, h, a = out["before"], out["hover"], out["after"]
    assert b["layout"] == layout, b
    # the hover really swaps the title for his bookmarks bar, and back
    assert b["title"] != "none" and b["bar"] == "none" and h["title"] == "none" and h["bar"] == "flex" and a["bar"] == "none", (b, h, a)
    # one height for the header in both states — the taller of the two (the bar's) — so nothing below it moves
    print(f"{layout}: header {b['h2']} → {h['h2']} → {a['h2']} px; chat log top {b['log']} → {h['log']} → {a['log']}")
    assert abs(b["h2"] - h["h2"]) < 0.5 and abs(a["h2"] - h["h2"]) < 0.5, (b["h2"], h["h2"], a["h2"])
    assert h["h2"] >= h["barH"] - 0.5, f"the header ({h['h2']} px) is lower than the bookmarks bar ({h['barH']} px)"
    for k in ("h2Top", "tabs", "log", "input"):
        assert b[k] is not None and abs(b[k] - h[k]) < 0.5 and abs(a[k] - h[k]) < 0.5, f"{k}: {b[k]} → {h[k]} → {a[k]}"
    assert os.path.getsize(shot) > 3000, shot
