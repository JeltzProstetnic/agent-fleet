"""CFG-1391 in a real headless Chrome, offline — the DEV 2026-12-09: "tabs with no live session and no background jobs like
<a project> should be closed in afos (i already closed it manually)". The counterpart of CFG-1333 (tabs that come by themselves): a
session's tab closes by itself once its project has had nothing going — no live session, no running job — for the grace.
The test server is test_autotabs_chrome's (the Coordinator; life, pilot and secret live, pilot and secret with a job; lab a
job only; quiet nothing). Measured by tests/autoclose.check.mjs on the DEV's layout (columns) and the mosaic, with the grace cut to
6 s on the page: pilot restarting (gone for ~2 s, back with a new session id) keeps its tab; life ending loses it after the
grace, lab's automatic tab too when its job ends; secret, holding an unsent line, stays until the line is gone; pilot's
tab, while he is on it, stays until he leaves it; the Coordinator's never goes; a reload brings none back. No real session or
file of the user's is touched."""
import json
import os
import subprocess

from test_autotabs_chrome import desk, pytestmark  # noqa: F401 — the offline fixture and the node + Chrome gate

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
COORD = "cfg-agent-fleet"


@pytest.mark.parametrize("layout", ["columns", "mosaic"])   # the DEV's desk is columns; CFG-1333's bug once passed on the mosaic only
def test_a_sessions_tab_closes_by_itself_once_nothing_is_going(desk, layout):  # noqa: F811
    shots = os.environ.get("CFG1391_SHOTS") or os.path.join(os.path.dirname(HERE), "shots")
    os.makedirs(shots, exist_ok=True)
    shot = os.path.join(shots, f"cfg1391-{layout}.png")
    r = subprocess.run(["node", os.path.join(HERE, "autoclose.check.mjs"), desk["base"], layout, shot], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:9000])
    assert out["errors"] == [], out["errors"]
    assert out["layout"] == layout
    assert out["defaultGrace"] == 180000, "the page's own grace: remote-session.sh's START_WAIT"
    s = out["start"]
    assert s["handTabs"] == ["life", "pilot", "secret"] and s["activeTab"] == COORD and s["draft"] == "half a thought", s
    assert s["tabs"] == [COORD, "life", "pilot", "secret", "lab"] and s["auto"] == ["lab"], s
    # a restart: gone for a moment, back with a new session id — the tab never left, still a hand tab in its place
    for k in ("restartGone", "restartStill", "restartBack"):
        assert out[k]["tabs"] == [COORD, "life", "pilot", "secret", "lab"] and out[k]["handTabs"] == ["life", "pilot", "secret"], (k, out[k])
    # life, secret and lab end: all still there inside the grace
    assert out["endedNow"]["tabs"] == [COORD, "life", "pilot", "secret", "lab"], out["endedNow"]
    assert "lab" in out["endedNow"]["auto"], "lab's tab came by itself and lingers through the grace"
    # after the grace: life's tab is gone — from the row and from the desktop's tabs, nothing remembered as closed; lab's
    # automatic tab too; secret stays (its unsent line); pilot goes on
    a = out["afterGrace"]
    assert a["tabs"] == [COORD, "pilot", "secret"], a
    assert a["handTabs"] == ["pilot", "secret"] and a["closed"] == {} and a["activeTab"] == COORD, a
    # secret opened (his) and its box emptied: it goes once he leaves it
    assert "secret" in out["secretOpen"]["tabs"] and out["secretOpen"]["activeTab"] == "secret", out["secretOpen"]
    d = out["draftGone"]
    assert d["tabs"] == [COORD, "pilot"] and d["handTabs"] == ["pilot"] and d["activeTab"] == COORD, d
    # he is on pilot's tab when it ends: it stays past the grace while he is there, and goes once he leaves
    k = out["activeKept"]
    assert k["tabs"] == [COORD, "pilot"] and k["activeTab"] == "pilot", k
    l = out["activeLeft"]
    assert l["tabs"] == [COORD] and l["handTabs"] == [] and l["activeTab"] == COORD and l["savedActive"] == COORD, l
    # a reload: nothing closed comes back; the Coordinator's tab was there at every step
    assert out["reloaded"]["tabs"] == [COORD] and out["reloaded"]["handTabs"] == [], out["reloaded"]
    assert os.path.getsize(shot) > 1000
