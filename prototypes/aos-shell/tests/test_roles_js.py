"""static/roles.js (CFG-1715 S2/S3, CFG-1741: the presentation widget, where a new agent chat opens, the ▾'s role rows) is tested
with node's own runner; this wrapper runs it inside the pytest suite."""
import os
import re
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))


def test_the_roles_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "roles.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test roles.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 5 and failed and failed.group(1) == "0"
