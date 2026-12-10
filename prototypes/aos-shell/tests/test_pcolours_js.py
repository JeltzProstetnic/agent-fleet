"""static/pcolours.js (CFG-1396) is tested with node's own runner; this wrapper runs it inside the pytest suite so one command
covers both sides, and checks the page wires both halves in before app.js (which calls them): the stylesheet's rules read the
persona's variables, every reply of a persona carries her key (data-pc) — her own chat's and a session reply that opens with her
name — and both places to set them exist (Settings › Personas, the Colour section of her ▾)."""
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


def test_the_chat_colour_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "pcolours.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test pcolours.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 8 and failed and failed.group(1) == "0"


def test_the_page_loads_both_halves_before_app_js_and_marks_every_persona_reply():
    html, app, css = _read("index.html"), _read("app.js"), _read("style.css")
    a = html.index('<script src="/app.js"></script>')
    assert 0 < html.index('<script src="/pcolours.js"></script>') < html.index('<script src="/pcolours-ui.js"></script>') < a
    assert "personasPanel()" in app and "colourSection(p" in app and "pcApply()" in app
    persona = re.search(r"function personaMsg\(.*?\n\}", app, re.S).group(0)
    assert '"data-pc"' in persona, "her own chat's replies carry her key"
    session = re.search(r"function sessionMsg\(.*?\n\}", app, re.S).group(0)
    assert "PColours.speaker(" in session and '"data-pc"' in session, "a session reply that opens with her name carries her key"
    assert re.search(r"\.msg\.ai\[data-pc\]\s*\{[^}]*background:\s*var\(--pc-bg,\s*var\(--bg2\)\)", css), "her bubble, else today's"
    assert re.search(r"\.msg\.ai\[data-pc\]\s*>\s*\.tx\s*\{[^}]*color:\s*var\(--pc-text,\s*inherit\)", css), "her text, else today's"
