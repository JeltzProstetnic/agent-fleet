"""CFG-1697 (the owner 2026-12-23 16:13: "left people widget still ocasionally visibly refreshes somehow. before this bug it was visually
stable like all the other widgets."): new mail — a newsletter under "other" is enough — made the People widget rebuild its body
with fresh face pictures that blinked until loaded. Measured in a real headless Chrome (tests/people_stable.check.mjs, the
messages fixture of test_msgs_chrome): after one more mail arrives and msgsLoad runs, every face on the People tiles is the same
picture as before, none is unloaded, and the new unread dot is there."""
import json
import os
import subprocess

from test_msgs_chrome import desk, HERE, pytestmark  # noqa: F401 — the fixture: fixture mail, no IMAP


def test_new_mail_never_reloads_the_people_pictures(desk):
    r = subprocess.run(["node", os.path.join(HERE, "people_stable.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    assert out["errors"] == [], out["errors"]
    assert out["sigChanged"] is True, out   # the new mail did reach the page
    assert out["before"] >= 3 and out["after"] == out["before"], out
    assert out["kept"] == out["before"] and out["notLoaded"] == 0, out   # no picture rebuilt: nothing blinks
    assert out["bobDot"] is True, out   # the change he should see is drawn
    # 23:2x, the owner: "as if the widget quickly resizes its contents from the bottom to its original height" — in the people view new
    # mail changes only the dots, so the body is never rebuilt (no re-layout), only the dots are set in place
    assert out["sameBody"] is True and out["sameTiles"] is True, out
