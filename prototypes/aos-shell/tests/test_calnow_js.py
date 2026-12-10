"""static/calnow.js (CFG-1374, the calendar's 'now' markers: the line, today's square, the next meeting's highlight and blink,
and when he joined) is tested with node's own runner; this wrapper runs it inside the pytest suite so one command covers both."""
import os
import re
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))


def test_the_calendar_now_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "calnow.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test calnow.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 19 and failed and failed.group(1) == "0"


def test_the_page_loads_it_before_app_js_and_draws_with_it():
    def read(name):
        with open(os.path.join(HERE, "..", "static", name), encoding="utf-8") as fh:
            return fh.read()
    html, app = read("index.html"), read("app.js")
    for s in ("/calnow.js", "/calnow-ui.js"):
        assert f'<script src="{s}"></script>' in html, s
        assert html.index(s) < html.index('<script src="/app.js">'), f"{s} must load before app.js"
    assert html.index("/calnow.js") < html.index("/calnow-ui.js")
    # the week and the month hand their freshly built grid to the markers before it is on the page (no flash without them)
    assert app.count("calNowApply(") >= 2
