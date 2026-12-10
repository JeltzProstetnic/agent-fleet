"""static/conview.js (CFG-1380) is tested with node's own runner against the golden drawing of tests/ccfixture.py's transcript;
this wrapper runs it inside the pytest suite, and checks the page loads it before app.js, which draws the console with it,
and that the stylesheet gives Claude Code's colours to what it draws."""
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


def test_the_console_drawing_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "conview.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test conview.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-6000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 9 and failed and failed.group(1) == "0"


def test_the_page_draws_the_console_with_conview_and_claude_codes_colours():
    html, app, css = _read("index.html"), _read("app.js"), _read("style.css")
    a = html.index('<script src="/app.js"></script>')
    assert html.index('<script src="/mdtable.js"></script>') < html.index('<script src="/conview.js"></script>') < a
    assert "ConView.line(m, el)" in app, "app.js consoleLine draws every entry through conview.js"
    assert "CON_MARK" not in app and "▸ " not in app.split("function consoleLine")[1][:400], "the old ▸ / └ marks are gone"
    # Claude Code's dark theme (bundled source, 2026-12-08): success rgb(78,186,101), error rgb(255,107,128), diffAdded
    # rgb(34,92,43), diffRemoved rgb(122,41,54); the sixteen terminal colours from Windows Terminal's default (Campbell)
    assert re.search(r"\.cl \.gut\.ok\s*\{[^}]*color:\s*rgb\(78, ?186, ?101\)", css)
    assert re.search(r"\.cl \.gut\.err\s*\{[^}]*color:\s*rgb\(255, ?107, ?128\)", css)
    assert re.search(r"\.cl \.dl\.add\s*\{[^}]*background:\s*var\(--con-add-bg,\s*rgb\(34, ?92, ?43\)\)", css)
    assert re.search(r"\.cl \.dl\.del\s*\{[^}]*background:\s*var\(--con-del-bg,\s*rgb\(122, ?41, ?54\)\)", css)
    for i in range(16):
        assert re.search(r"\.a-f%d\s*\{\s*color:" % i, css) and re.search(r"\.a-g%d\s*\{\s*background:" % i, css), f"colour {i}"
