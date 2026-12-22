"""What's next › Tasks: a task card keeps a usable text column in a narrow widget (the user 2026-12-22 13:04 in AFOS: "their line
breaks after very word leave a lot of horitontal space blank and makes the task part almost unusable"). Drawn with AFOS's own
static/style.css in a real headless Chrome by tests/nexttasks.check.mjs; a screenshot lands in NEXTTASKS_SHOTS (default /tmp)."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME

HERE = os.path.dirname(os.path.abspath(__file__))
CSS = os.path.join(os.path.dirname(HERE), "static", "style.css")
SHOTS = os.environ.get("NEXTTASKS_SHOTS", "/tmp")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def _measure(width):
    r = subprocess.run(["node", os.path.join(HERE, "nexttasks.check.mjs"), CSS, str(width), os.path.join(SHOTS, f"nexttasks-{width}.png")],
                       capture_output=True, text=True, timeout=90)
    assert r.returncode == 0, r.stderr[-2000:]
    m = json.loads(r.stdout.strip().splitlines()[-1])
    assert m["styled"] == "flex", m   # AFOS's style.css is really applied
    return m


@pytest.mark.parametrize("width", [300, 360, 420])
def test_a_narrow_list_gives_the_text_the_card_width_and_puts_the_buttons_below(width):
    m = _measure(width)
    print(m)
    assert m["grow"] >= 0.6 * m["card"], m        # the text is not squeezed beside the buttons
    assert m["lines"] <= 4, m                        # not one word per line
    assert m["actsTop"] >= m["textBottom"] - 1, m    # the buttons went to their own line


def test_a_wide_list_keeps_text_and_buttons_on_one_row():
    m = _measure(900 - 20)
    print(m)
    assert m["actsTop"] < m["textBottom"], m         # side by side, as before
    assert m["lines"] == 1, m
