"""extension/afos-hands/background.js's docked windows (CFG-1328 Q-1328-9) against a fake `chrome` in node's vm — this
wrapper runs tests/dock_worker.test.mjs inside the pytest suite so one command covers both sides."""
import os
import re
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))


def test_the_worker_opens_places_hides_and_closes_docked_windows():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "dock_worker.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test dock_worker.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 9 and failed and failed.group(1) == "0"
