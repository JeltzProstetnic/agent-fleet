"""extension/afos-hands/background.js with two AFOS servers at once and in the Z8 browser's viewer mode (CFG-1302 S3) against a
fake `chrome` in node's vm — this wrapper runs tests/hands_multi.test.mjs inside the pytest suite so one command covers both."""
import os
import re
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))


def test_the_worker_pairs_two_afos_servers_and_runs_the_viewer_mode():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "hands_multi.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test hands_multi.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 9 and failed and failed.group(1) == "0"
