"""The placeholder register (static/nyi.js, CFG-1251) is tested with node's own runner; this wrapper runs it inside the
pytest suite so one command covers both sides."""
import os
import re
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))


def test_the_placeholder_register_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "nyi.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    skipped = re.search(r"^# skipped (\d+)", r.stdout, re.M)   # the owner-doc checks skip in the public template
    print(f"node --test nyi.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) + int(skipped.group(1) if skipped else 0) >= 8 and int(passed.group(1)) >= 6 and failed and failed.group(1) == "0"
