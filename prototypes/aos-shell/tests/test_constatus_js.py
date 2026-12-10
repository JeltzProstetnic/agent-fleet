"""static/constatus.js (CFG-1271) is tested with node's own runner; this wrapper runs it inside the pytest suite so one command
covers both sides, and checks the page wires both halves in before app.js (which calls them), that the stylesheet colours a
diff's removed lines red and added lines green while its unchanged lines take the console's result colour (CFG-1324's
setting), and that the status line sticks to the console's bottom."""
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


def test_the_console_status_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "constatus.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test constatus.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 5 and failed and failed.group(1) == "0"


def test_the_page_wires_the_status_line_and_the_diff_colours():
    html, app, css = _read("index.html"), _read("app.js"), _read("style.css")
    a = html.index('<script src="/app.js"></script>')
    assert 0 < html.index('<script src="/constatus.js"></script>') < html.index('<script src="/constatus-ui.js"></script>') < a
    assert "conStatusEl(" in app, "the console view draws the status line through constatus-ui.js"
    assert "v.live.context} % context —" not in app, "the old centred '— project · status · N % context —' line is gone"
    # CFG-1380: an Edit's diff is drawn by conview.js as Claude Code draws it — removed on red, added on green (Claude Code's
    # diffRemoved / diffAdded backgrounds), unchanged in the result colour (so CFG-1324's result setting colours them too);
    # tests/test_conview_js.py holds the backgrounds
    assert re.search(r"\.cl \.dl\.ctx\s*\{[^}]*color:\s*var\(--con-result", css), "unchanged lines: the result colour"
    st = re.search(r"\.cl\.status\s*\{[^}]*\}", css).group(0)
    assert "position: sticky" in st and re.search(r"bottom: -?\d+px", st), f"the status line stays at the console's bottom while the log scrolls: {st}"
    assert re.search(r"html\.phone \.cl\.status\s*\{[^}]*flex-wrap: wrap", css), "on a phone the segments wrap instead of widening the console"
