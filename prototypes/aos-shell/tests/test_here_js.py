"""static/here.js (CFG-1302 S2) is tested with node's own runner; this wrapper runs it inside the pytest suite. It also
checks the page's wiring: here.js and here-ui.js load before app.js, the fleet-state poll hands `here` to hereCheck (the
reload when another machine answers, the header's note and its one click), and the header has the note's slot."""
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


def test_the_here_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "here.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test here.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 4 and failed and failed.group(1) == "0"


def test_the_page_loads_here_before_app_js_and_the_poll_hands_it_the_state():
    html = _read("index.html")
    assert html.index('<script src="/here.js"></script>') < html.index('<script src="/here-ui.js"></script>') < html.index('<script src="/app.js"></script>')
    assert '<span id="herenote" class="buildnote herenote" role="status" hidden></span>' in html, "the note's slot in the header, next to the update notice"
    night = _read("night-ui.js")
    assert "hereCheck(fs.here)" in night, "every fleet-state poll (5 s) hands `here` over"
    ui = _read("here-ui.js")
    assert "Here.switched(HERE_SEEN, h.machine)" in ui and "location.reload()" in ui, "another machine answers: a fresh page of it"
    assert 'api("/api/here", { to: "z8" })' in ui, "the one click back asks the local AFOS for the Z8"
    assert "Here.note(h)" in ui
