"""CFG-1756 in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server. The user 2026-12-24 19:1x: "track for cfg
that this needs to be discernible better on the console. in the real console this is recognizable, in afos console mode it looks
too similar to idling". Measured by tests/wfwait.check.mjs, the Coordinator's session made to wait on a Workflow in the page's own
polls: the chat ends in the wait's line, the console shows it above the status line in place of the idle cursor, the tab's dot is
the turning ring — and once it is idle again, the idle ones. No real session or file of the user's is touched."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
LABEL = "waiting on workflow nightly-sweep-1 · 1/2 · 55m50s"
HINT = " — it reads your line now; the workflow keeps running"


def test_a_workflow_wait_is_its_own_line_and_dot_in_chat_and_console(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "wfwait.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    assert out["errors"] == [], out["errors"]
    c = out["chat"]
    assert out["chatOnMs"] is not None and c["shown"] and c["last"] and not c["dots"], c
    assert c["label"] == LABEL and c["hint"] == HINT and c["glyph"] == "◯", c
    d = out["dot"]
    assert out["dotOnMs"] is not None and "workflow" in d["cls"] and "idle" not in d["cls"] and d["anim"] == "wfturn", d
    k = out["con"]
    assert out["conOnMs"] is not None and k["state"] == "cl wfwait" and k["count"] == 1 and k["aboveStatus"], k
    assert k["label"] == LABEL and k["hint"] == HINT and k["colour"] == "rgb(215, 119, 87)", k
    o = out["conOff"]
    assert out["conOffMs"] is not None and o["state"] == "cl idle" and o["count"] == 1 and o["aboveStatus"], o
    assert out["dotOffMs"] is not None and "idle" in out["dotOff"]["cls"] and out["dotOff"]["anim"] == "ccidle", out["dotOff"]
    assert out["chatOff"]["shown"] is False, out["chatOff"]
