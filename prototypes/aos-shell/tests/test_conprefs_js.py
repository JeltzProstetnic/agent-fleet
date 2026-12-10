"""static/conprefs.js (CFG-1324) is tested with node's own runner; this wrapper runs it inside the pytest suite so one command
covers both sides, and checks the page wires both halves in before app.js (which calls them), and that the console's text size
is no longer hard-set in the stylesheet (the DEV: the input box's size is the default)."""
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


def test_the_console_settings_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "conprefs.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test conprefs.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 8 and failed and failed.group(1) == "0"   # 8: CFG-1362's device settings


def test_the_page_loads_both_halves_before_app_js_and_the_stylesheet_no_longer_fixes_the_size():
    html, app, css = _read("index.html"), _read("app.js"), _read("style.css")
    a = html.index('<script src="/app.js"></script>')
    assert 0 < html.index('<script src="/conprefs.js"></script>') < html.index('<script src="/conprefs-ui.js"></script>') < a
    assert '<div id="conpop"' in html, "the gear's popover lives at the body level, like the other menus (never clipped by the tab row)"
    assert "conGear(" in app and "consolePanel()" in app and "conStyle(" in app
    rule = re.search(r"\.console\s*\{[^}]*\}", css).group(0)
    assert "font-size" not in rule, f"the console inherits its size from the page, as the input box does: {rule}"
    assert "var(--con-bg" in rule, rule
    for k in ("user", "assistant", "tool", "result"):
        assert re.search(r"\.cl\.%s\s*\{[^}]*var\(--con-%s" % (k, k), css), f".cl.{k} takes its colour from the console's variable"
