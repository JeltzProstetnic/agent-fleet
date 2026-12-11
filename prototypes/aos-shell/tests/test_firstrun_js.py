"""static/firstrun.js (CFG-1327 S2, UN-091) is tested with node's own runner; this wrapper runs it inside the pytest suite and
checks the page wires the first run in: both halves load before app.js, render() draws the first run (the chat only, with its
card) while the server says so, the five onboarding cards no longer open by themselves on a first start (Q-1327-6: superseded
by the UN-091 minimum), "Run onboarding again" starts the first run again, and every first-run rule in the stylesheet is
scoped to html.firstrun — the desk's rules stay what they were."""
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


def test_the_first_run_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "firstrun.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test firstrun.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 9 and failed and failed.group(1) == "0"


def test_the_page_wires_the_first_run():
    html, app, night, css = _read("index.html"), _read("app.js"), _read("night-ui.js"), _read("style.css")
    a = html.index('<script src="/app.js"></script>')
    assert 0 < html.index('<script src="/firstrun.js"></script>') < html.index('<script src="/firstrun-ui.js"></script>') < a
    # render(): the first run before the phone, the mosaic and the columns — the chat with its card, whatever the layout
    body = app[app.index("function render() {"):app.index("// CFG-1392: a redraw of the desk made every picture new")]
    assert "FirstRun.on(S)" in body and "renderFirstRun(" in body and "firstRunOff()" in body
    assert body.index("renderFirstRun(") < body.index("renderPhone()")
    # the five cards no longer open by themselves on a first start (the first run does); "What I know about you" still uses them
    load = app[app.index("async function load(quiet) {"):app.index("const signal = async")]
    assert "onboarding(0)" not in load, "the old cards over the desk are superseded by the first run (Q-1327-6)"
    assert "onboarding(1, true)" in night
    assert "/api/firstrun" in night and "restart" in night, "Run onboarding again: the first run again"
    # CFG-1444: the desk step draws the optional extension steps (firstrun.js card().extensions) as a numbered list
    ui = _read("firstrun-ui.js")
    desk = ui[ui.index("function frDesk("):]
    assert "c.extensions" in desk and '"fr-ext"' in desk and 'el("ol"' in desk
    # the first run's rules never leak into the desk: every selector in its block starts with html.firstrun
    start = css.index("/* ---------- the first run (CFG-1327 S2")
    block = re.sub(r"/\*.*?\*/", "", css[start:css.index("/* ---------- end of the first run", start)], flags=re.S)
    sels = re.findall(r"(?m)^([^/@{}\n][^{}\n]*)\{", block)
    assert sels, "the first run has rules of its own"
    for sel in sels:
        for part in sel.split(","):
            part = part.strip()
            assert part.startswith("html.firstrun"), f"a first-run rule without the html.firstrun scope: {part!r}"
