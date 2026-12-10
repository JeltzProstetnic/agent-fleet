"""extension/afos-hands/background.js against a page that moved off the AFOS origin between the worker's tab check and
its injection (CFG-1328 review round 2, N4) — tested with node's own runner and a fake `chrome`; this wrapper runs it
inside the pytest suite so one command covers both sides."""
import os
import re
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))


def test_the_worker_drops_a_page_that_moved_off_afos_between_check_and_inject():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "hands_worker.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test hands_worker.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 5 and failed and failed.group(1) == "0"
