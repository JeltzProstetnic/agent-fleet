"""static/pcoff.js (CFG-1302 S1) is tested with node's own runner; this wrapper runs it inside the pytest suite so one command
covers both sides. It also checks the page loads the module before app.js and uses it where a PC action's words are drawn."""
import os
import re
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
STATIC = os.path.join(os.path.dirname(HERE), "static")


def test_the_pcoff_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "pcoff.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test pcoff.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 3 and failed and failed.group(1) == "0"


def test_the_page_loads_pcoff_before_app_js_and_draws_pc_off_where_the_pc_speaks():
    with open(os.path.join(STATIC, "index.html"), encoding="utf-8") as fh:
        html = fh.read()
    assert html.index('<script src="/pcoff.js"></script>') < html.index('<script src="/app.js"></script>')
    with open(os.path.join(STATIC, "app.js"), encoding="utf-8") as fh:
        js = fh.read()
    assert "PcOff.toast(r, `${x.name} could not be started`)" in js, "a taskbar launch says PC off"
    assert 'PcOff.toast(r, "No player answered")' in js, "the media keys say PC off"
    assert 'PcOff.toast(x, "That file is no longer in the recent list")' in js, "a recent document says PC off"
    assert "PcOff.off(APPS.pc)" in js and '"tb-off"' in js, "the taskbar shows PC off in place of the pinned apps"
    assert "PcOff.note(S.pc)" in js, "the Documents widget's recent view carries the note"
    with open(os.path.join(STATIC, "style.css"), encoding="utf-8") as fh:
        assert ".tb-off" in fh.read()
