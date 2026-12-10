"""static/phone.js (CFG-1310, UN-126) is tested with node's own runner; this wrapper runs it inside the pytest suite so one
command covers both sides, and checks the page wires both halves in before app.js (which calls them), carries the team button
and the panels' close button (Q-1310-TEAM; the DEV: the panels full screen on the phone "with a close button"), and that every
phone rule in the stylesheet is scoped to html.phone — the desk's rules stay what they were."""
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


def test_the_phone_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "phone.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test phone.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 6 and failed and failed.group(1) == "0"


def test_the_page_wires_the_phone_halves_the_team_button_and_the_panel_close_button():
    html, app, css = _read("index.html"), _read("app.js"), _read("style.css")
    a = html.index('<script src="/app.js"></script>')
    assert 0 < html.index('<script src="/phone.js"></script>') < html.index('<script src="/phone-ui.js"></script>') < a
    # the pure half loads before the badge code: placeBadge keeps the badge out of the hidden taskbar on a phone
    assert html.index('<script src="/phone-ui.js"></script>') < html.index('<script src="/pstate-ui.js"></script>')
    bar = html[html.index('<header id="bar">'):html.index("</header>")]
    assert 'id="teambtn"' in bar and bar.index('id="teambtn"') < bar.index('id="acct"'), "the team button sits in the top bar's right group, before the account chip"
    assert re.search(r'id="panel-x"', html), "the panels' close button, a sibling after #infra so CSS can show it with the panel"
    assert html.index('id="infra"') < html.index('id="panel-x"')
    assert re.search(r'<button data-p="settings"[^>]*>.*?<span class="nl">Settings</span>', html, re.S), "the labels in a span the phone can hide"
    assert "phoneSync()" in app and "renderPhone()" in app and "phoneOn()" in app
    # the phone's rules never leak into the desk: every selector in the phone block starts with html.phone (or is the two buttons' resting state)
    block = re.sub(r"/\*.*?\*/", "", css[css.index("/* ---------- a phone (CFG-1310"):], flags=re.S)
    for sel in re.findall(r"(?m)^([^/@{}\n][^{}\n]*)\{", block):   # a selector and its { on one line, as this file writes them
        for part in sel.split(","):
            part = part.strip()
            assert part.startswith("html.phone") or part in ("#teambtn", "#panel-x"), f"a phone rule without the html.phone scope: {part!r}"
