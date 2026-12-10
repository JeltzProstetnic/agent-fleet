"""static/pplx.js (CFG-1300, Q-PPLX-SOURCES) is tested with node's own runner; this wrapper runs it inside the pytest suite
so one command covers both sides, and checks the page wires it in (before app.js, which calls it) with the "coming" placeholder
of CFG-1299 gone."""
import os
import re
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
STATIC = os.path.join(os.path.dirname(HERE), "static")


def _read(name):
    with open(os.path.join(STATIC, name), encoding="utf-8") as fh:
        return fh.read()


def test_the_pplx_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "pplx.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test pplx.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 4 and failed and failed.group(1) == "0"


def test_the_page_loads_pplx_js_before_app_js_and_the_coming_placeholder_is_gone():
    html, app, nyi = _read("index.html"), _read("app.js"), _read("nyi.js")
    assert 0 < html.index('<script src="/pplx.js"></script>') < html.index('<script src="/app.js"></script>')
    assert "Pplx.sourceItems(" in app and "pplx-sources" in app and "/api/pplx-model" in app and "pplx-model" in app
    assert "coming (CFG-1300)" not in app and "brain-perplexity" not in nyi
