"""static/endtab.js (CFG-1451, the × on a session tab ends the session) is tested with node's own runner; this wrapper runs it
inside the pytest suite and checks the page wires the module in before the two halves that call it (chatw-ui.js, app.js), that
the stylesheet draws an ending × red and blinking, and that the DOM half asks before it ends."""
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


def test_the_endtab_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "endtab.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test endtab.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 6 and failed and failed.group(1) == "0"


def test_the_page_wires_the_module_before_its_callers_and_the_stylesheet_blinks_the_ending_x_red():
    html, app, chatw, css, night = _read("index.html"), _read("app.js"), _read("chatw-ui.js"), _read("style.css"), _read("night-ui.js")
    assert html.index('<script src="/endtab.js"></script>') < html.index('<script src="/chatw-ui.js"></script>') < html.index('<script src="/app.js"></script>')
    # the × asks first, in both tab rows; the session is ended through the server, never hidden while it lives
    assert "dupAsk(EndTab.END_Q)" in app and "dupAsk(EndTab.INTERRUPT_Q)" in app
    assert "/end`" in app and '{ op }' in app, "POST /api/session/<p>/end {op}"
    assert "closeTab(t, () => chatwCloseTab(key, t))" in chatw, "a chat widget's session tab goes the same way"
    assert "endPaint()" in night and "endSweep()" in night, "the × repainted and the outcomes acted on with every fleet-state poll"
    rule = re.search(r"\.tab \.x\.ending\s*\{[^}]*\}", css)
    assert rule, "a rule for the ending ×"
    print(rule.group(0))
    assert "animation" in rule.group(0) and "blink" in rule.group(0), "it blinks"
    assert re.search(r"color:\s*(#e5534b|#f[0-9a-f]{5}|red|var\(--warn\))", rule.group(0)), "it is red"


def test_the_stylesheet_blinks_the_loop_circle_yellow_while_the_session_restarts():
    """CFG-1477 (the user 2026-12-12: "should be yellow loop circle blinking"; "THE loop circle thats already in the tab button
    should blink"): the tab's own ↻ (.tloop) gets the class, and the rule makes it yellow and blinking."""
    css, night = _read("style.css"), _read("night-ui.js")
    rule = re.search(r"\.tab \.tloop\.restarting\s*\{[^}]*\}", css)
    assert rule, "a rule for the restarting ↻"
    print(rule.group(0))
    assert "animation" in rule.group(0) and "blink" in rule.group(0), "it blinks"
    assert re.search(r"color:\s*(var\(--acc\)|#f2b84b)", rule.group(0)), "it is yellow (the accent, #f2b84b)"
    assert css.index(".tab .tloop.on") < rule.start(), "declared after the loop's own colour, so it wins over a looping ↻'s"
    assert '" restarting"' in night, "tabState puts the class on the ↻ itself"
