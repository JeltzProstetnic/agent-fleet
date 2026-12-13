"""CFG-1477 in a real headless Chrome, offline. The user 2026-12-12 ~18:26, verbatim: "the x blinking red and \"this session is
shutting down\" is wrong for a session that is clearing and restarting, should be yellow loop circle blinking, \"this session is
restarting for fresh context\" and the x stays gray"; 18:30: "not A yellow loop circle. THE loop circle thats already in the tab
button should blink". The test server of tests/test_endtab_chrome.py (its stub fleet-session.sh logs every call), with a live
cls-restart driver marker for alpha in its follow dir — the caretaker's restart, the "driver" this test process — until the check
script removes it. Measured by tests/restarttab.check.mjs: alpha's own ↻ yellow and blinking (computed style) with the user's
sentence as its title, its × gray and still, a click on either typing nothing and asking nothing, a chat widget's × the same, and
both back to normal once the marker is gone. Nothing is typed into any session."""
import json
import os
import subprocess
import time

from aos import ending
from test_endtab_chrome import HERE, desk, pytestmark  # noqa: F401 — the fixture and the skip mark are shared
from test_night_server import calls

YELLOW, GRAY = "rgb(242, 184, 75)", "rgb(107, 118, 137)"   # --acc and --ink3 (style.css)


def test_the_loop_circle_blinks_yellow_and_the_x_stays_gray_while_the_session_restarts(desk):
    (desk["tmp"] / "follow" / "driver.21").write_text(f"{os.getpid()}\n{ending.proc_start(os.getpid())}\ncls-restart\n{int(time.time())}\n")
    shots = os.environ.get("CFG1477_SHOTS") or os.path.join(os.path.dirname(HERE), "shots")
    os.makedirs(shots, exist_ok=True)
    shot = os.path.join(shots, "cfg1477-restarting.png")
    r = subprocess.run(["node", os.path.join(HERE, "restarttab.check.mjs"), desk["base"], str(desk["tmp"]), shot], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    # THE ↻ already in the tab button: yellow, blinking, the user's sentence
    lp = out["loop"]
    assert "restarting" in lp["cls"] and lp["color"] == YELLOW and lp["animation"] == "blink", lp
    assert lp["title"] == "This session is restarting for fresh context", lp["title"]
    # the × stays gray — no red, no blink, no "shutting down"
    x = out["x"]
    assert "ending" not in x["cls"] and x["color"] == GRAY and x["animation"] == "none", x
    assert x["title"].startswith("This session is restarting for fresh context") and "shutting down" not in x["title"], x["title"]
    # clicks meanwhile: nothing typed, nothing asked, said why
    assert out["loopClick"]["dialog"] is False and "restarting for fresh context" in out["loopClick"]["toast"], out["loopClick"]
    assert out["xClick"]["dialog"] is False and out["xClick"]["job"] is None and "restarting for fresh context" in out["xClick"]["toast"], out["xClick"]
    # a chat widget's tab: the × gray there too
    w = out["widgetX"]
    assert "ending" not in w["cls"] and w["color"] == GRAY and w["animation"] == "none" and w["title"].startswith("This session is restarting"), w
    # the restart done: back to normal everywhere
    assert "end this session" in out["widgetAfter"]["title"] and "ending" not in out["widgetAfter"]["cls"], out["widgetAfter"]
    a = out["afterLoop"]
    assert "restarting" not in a["cls"] and a["animation"] == "none" and a["title"] != "This session is restarting for fresh context", a
    assert "end this session" in out["afterX"]["title"] and out["afterX"]["color"] == GRAY, out["afterX"]
    assert calls(desk["tmp"], "send") == [] and calls(desk["tmp"], "stop") == [] and calls(desk["tmp"], "interrupt") == [], "nothing typed"
    assert os.path.getsize(shot) > 500
