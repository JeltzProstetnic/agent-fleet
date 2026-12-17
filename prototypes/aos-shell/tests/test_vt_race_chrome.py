"""CFG-1494 in a real headless Chrome, offline, on tests/test_qpin_chrome.py's test server: the renderer crash the Z8 saw in
tests/test_opens_chrome.py ("Target crashed" where a closed chat widget's document lands in the chat). A Chrome trace of a hung
run showed the renderer's main thread blocked for good (0 CPU) inside the task posted by cc/trees/layer_tree_host.cc
NotifyTransitionRequestsFinished — the view transition load() starts for the desk morph — right after a direct render() (openTab,
from the take's answer) had rebuilt the desk while that morph was still capturing it. Measured by tests/vt_race.check.mjs, which
forces that order ten times: the page must keep answering, and the desk must show the tab opened last."""
import json
import os
import shutil
import subprocess

import pytest

from test_qpin_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def test_a_redraw_during_a_desk_morph_leaves_the_page_answering(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "vt_race.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out))
    assert not out["crashed"], "the renderer crashed"
    assert out["errors"] == [], out["errors"]
    assert out["before"]["lit"] == "cfg-agent-fleet", out["before"]
    assert out["after"]["lit"] == "waity" and {"alpha", "waity"} <= set(out["after"]["tabs"]), out["after"]
    assert out["after"]["cols"] == out["before"]["cols"], "the desk after the morphs holds the same widgets"
