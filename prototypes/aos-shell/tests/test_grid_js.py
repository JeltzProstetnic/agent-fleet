"""CFG-1373 (UN-138): the layout model's pure operations (static/grid.js) and the mosaic's columns (static/mosaic.js) are
tested with node's own runner; this wrapper runs them inside the pytest suite so one command covers both sides."""
import os
import re
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))


@pytest.mark.parametrize("name,least", [("grid.test.mjs", 13), ("mosaicgroups.test.mjs", 6)])
def test_the_layout_model_tests_pass_under_node(name, least):
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, name)], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test {name}: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= least and failed and failed.group(1) == "0"
