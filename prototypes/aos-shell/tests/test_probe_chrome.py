"""CFG-1766 in a real headless Chrome, offline (the `two` fixture of test_machines_server: the stub fleet-session.sh here, a FAKE Z8
answered by a fake runner — no ssh, no real session). Measured by tests/probe.check.mjs: the list here fails and the Z8's snapshot
says its own list failed — every session stays, its tab marked "status unknown" with the whole label as its hover, its chat and
its project tile saying "status unknown — probe slow (…)", never "has no live session"; then both answer, here without lab: lab
is gone (its chat offers Start it again), no tab is marked any more."""
import json
import os
import shutil
import subprocess

import pytest

from test_machines_server import SNAP, two  # noqa: F401 — the server with the fake Z8
from test_machines import ran

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
FAILED = dict(SNAP, sessions=[], errors=["fleet-session.sh list could not run: timed out after 30 seconds"],
              probe={"ok": False, "s": 30.0, "why": "no answer within 30 s"})


def test_a_failed_probe_keeps_every_session_marked_and_a_probe_that_answered_ends_one_in_chrome(two):  # noqa: F811
    app, tmp = two["app"], two["tmp"]
    open(os.path.join(app.cfg.state_dir, "onboarded"), "w").close()
    flag = tmp / "z8-list-fails"
    two["fake"].answers[("z8", "snapshot")] = lambda p: ran(out=json.dumps(FAILED if flag.exists() else SNAP))
    lines = []
    app.probe.log = app.machines.log = lines.append
    r = subprocess.run(["node", os.path.join(HERE, "probe.check.mjs"), two["base"], str(tmp)], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-12000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:8000])
    print(lines)
    assert out["errors"] == [], out["errors"]
    b = out["before"]
    assert not any(t["stale"] for t in b["tabs"].values()) and b["chat"]["stale"] is None, b
    f = out["failed"]
    for key in ("lab", "cfg-agent-fleet", "lab@z8", "notes@z8"):
        assert f["tabs"][key]["stale"] is True and f["tabs"][key]["mark"] == "status unknown", (key, f["tabs"].get(key))
    assert f["tabs"]["lab"]["title"].startswith("status unknown — probe slow (exit "), f["tabs"]["lab"]
    assert f["tabs"]["lab@z8"]["title"] == "status unknown — probe slow (Z8: no answer within 30 s)", f["tabs"]["lab@z8"]
    c = f["chat"]
    assert c["tab"] == "lab" and c["stale"].startswith("status unknown — probe slow (") and c["start"] is False, c
    assert not any("no live session" in s for s in c["sys"]), c["sys"]
    if f["tile"] is not None:   # the projects widget on this desk: its line says it too
        assert f["tile"]["stale"] is True and f["tile"]["st"].startswith("status unknown — probe slow ("), f["tile"]
    assert f["probe"]["ok"] is False
    k = out["back"]
    assert "lab" not in k["tabs"] or k["tabs"]["lab"]["stale"] is False, k["tabs"]
    assert k["tabs"]["lab@z8"]["stale"] is False and k["chat"]["start"] is True and k["probe"] == {"ok": True}, k
    if k["tile"] is not None:
        assert k["tile"]["stale"] is False and not k["tile"]["st"].startswith("status unknown"), k["tile"]
    assert any(l.startswith("probe fleet-session.sh list failed after ") for l in lines), lines
    assert any(l.startswith("probe Z8 snapshot failed after 30.0 s: Z8: no answer within 30 s") for l in lines), lines
