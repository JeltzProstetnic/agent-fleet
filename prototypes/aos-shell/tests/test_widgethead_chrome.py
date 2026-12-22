"""A widget header with tabs (People, Projects, Documents) gives the tabs their own line below the title and the hover tools,
so the tools' reserved space never shrinks them (the user 2026-12-22 13:10: "the tabs of people and projects widgets are no longer
usable atm because too much space is reserved for all the top lef mini buttons shrinking the tabs away … make two header
lines … the what's next widget does it niocely"). A header without tabs stays one line. Drawn with AFOS's own style.css in a
real headless Chrome by tests/widgethead.check.mjs; screenshots in WIDGETHEAD_SHOTS (default /tmp)."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME

HERE = os.path.dirname(os.path.abspath(__file__))
CSS = os.path.join(os.path.dirname(HERE), "static", "style.css")
SHOTS = os.environ.get("WIDGETHEAD_SHOTS", "/tmp")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def _measure(width):
    r = subprocess.run(["node", os.path.join(HERE, "widgethead.check.mjs"), CSS, str(width), os.path.join(SHOTS, f"widgethead-{width}.png")],
                       capture_output=True, text=True, timeout=90)
    assert r.returncode == 0, r.stderr[-2000:]
    m = json.loads(r.stdout.strip().splitlines()[-1])
    assert m["styled"] == "flex", m   # AFOS's style.css is really applied
    print(m)
    return m


@pytest.mark.parametrize("width", [260, 320, 480])
def test_the_tabs_get_their_own_line_and_every_tab_its_full_width(width):
    m = _measure(width)
    assert m["segTop"] >= m["titleBottom"] - 1, m                 # below the title line, as in What's next
    assert m["segTop"] - m["titleBottom"] <= 14, m                # directly below: the hidden note and tools stay on the title line
    assert m["segRight"] - m["segLeft"] <= sum(t["shown"] for t in m["tabs"]) + 12, m   # the pill as wide as its tabs
    assert all(t["shown"] >= t["needs"] for t in m["tabs"]), m    # no tab squeezed
    assert m["segRight"] <= m["h2Right"], m                       # inside the widget


def test_a_header_without_tabs_stays_one_line():
    m = _measure(320)
    assert m["plainHeight"] <= m["titleHeight"] + 12, m
