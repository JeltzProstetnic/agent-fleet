"""CFG-1340 (the DEV 2026-12-07: "afos window on WSL machine after some resizing back and forth has its rightmost column reach
beyond the actual window and is cut off horizontally") in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test
server. Measured by tests/deskfit.check.mjs: the window goes 5120 → 2560 → 1900 → 1280 → 2560 → 900 → 700 (the phone) → 2560
→ 5120 → 1600 → 5120 → 2560, and after every step every column (or mosaic cell) ends inside the window and the page does not
scroll sideways. Columns with the default widths (the user's work desktop, any desktop after "Reset layout") cut the rightmost
column off before the fix: each column then kept at least its content's unbreakable width (the chat's row of tabs, the
Documents header's tabs), so a narrower window pushed the right column out. Dragged widths and the mosaic are measured too.
A screenshot at 2560 after the back and forth lands where the caller says (CFG1340_SHOTS, default /tmp/claude-1000)."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
SHOTS = os.environ.get("CFG1340_SHOTS", "/tmp/claude-1000")


def _run(desk, layout, widths):  # noqa: F811
    os.makedirs(SHOTS, exist_ok=True)
    shot = os.path.join(SHOTS, f"cfg1340-{layout}-{widths}.png")
    r = subprocess.run(["node", os.path.join(HERE, "deskfit.check.mjs"), desk["base"], layout, widths, shot],
                       capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps([{k: s[k] for k in ("w", "vw", "past", "docOverflowX", "phone")} | {"boxes": [(b["id"], b["l"], b["r"]) for b in s["boxes"]]}
                      for s in out["steps"]], indent=0)[:9000])
    assert out["errors"] == [], out["errors"]
    assert os.path.getsize(shot) > 10000, shot
    return out


def _fits(out):
    """Every step: the widgets end inside the window (the desk's own 20 px padding may stay) and nothing scrolls sideways."""
    for s in out["steps"]:
        assert s["past"] <= 0, f"at {s['w']} px the rightmost widget ends {s['past']} px past the window: {s['boxes']}"
        assert s["docOverflowX"] <= 0, f"at {s['w']} px the page scrolls {s['docOverflowX']} px sideways"
    phone = [s for s in out["steps"] if s["phone"]]
    assert [s["w"] for s in phone] == [700], "only the 700 px step is the phone"


def _shares(step):
    b = {x["id"]: x["w"] for x in step["boxes"]}
    return b["col-left"], b["col-center"], b["col-right"]


@pytest.mark.parametrize("widths", ["default", "dragged"])
def test_the_columns_stay_inside_the_window_through_resizing(desk, widths):  # noqa: F811
    out = _run(desk, "columns", widths)
    _fits(out)
    for s in out["steps"]:
        if not s["phone"]:
            assert [x["id"] for x in s["boxes"]] == ["col-left", "col-center", "col-right"], s["boxes"]
            assert s["wsized"] is (widths == "dragged"), s
    # at full width the columns keep the widths they had: the default 1 : 1.55 : 1, or the dragged 0.21 : 0.53 : 0.26
    for s in (x for x in out["steps"] if x["w"] == 5120):
        left, center, right = _shares(s)
        if widths == "default":
            assert abs(center / left - 1.55) < 0.02 and abs(right - left) <= 1, (left, center, right)
        else:
            assert abs(left / right - 0.21 / 0.26) < 0.02 and abs(center / right - 0.53 / 0.26) < 0.02, (left, center, right)
    # the same widths at the same window size, before and after the back and forth
    at2560 = [_shares(s) for s in out["steps"] if s["w"] == 2560]
    assert len(set(at2560)) == 1, at2560


def test_the_mosaic_stays_inside_the_window_through_resizing(desk):  # noqa: F811
    _fits(_run(desk, "mosaic", "default"))
