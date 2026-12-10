"""The page while app.js (the last script, which defines $) is still loading: nothing loaded before it may throw. Measured
2026-12-05 in the full suite under load: "$ is not defined" from autocls-ui.js's 250 ms tick, which fired before app.js ran.
tests/loadorder.check.mjs holds app.js back 1.5 s in a real headless Chrome and collects every page error."""
import json
import os
import shutil
import subprocess

import pytest

from test_pstate_chrome import CHROME, desk  # noqa: F401 — the same offline test server

HERE = os.path.dirname(os.path.abspath(__file__))
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


def test_no_script_throws_while_app_js_is_still_loading(desk):  # noqa: F811
    r = subprocess.run(["node", os.path.join(HERE, "loadorder.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    assert out["appLoaded"] is True, out
    assert out["errors"] == [], out["errors"]
