"""static/chatprefs.js (CFG-1357, the chat view's look) is tested with node's own runner; this wrapper runs it inside the pytest
suite so one command covers both sides, and checks the page wires both halves in before app.js (which calls them) and that the
stylesheet takes the chat's look from its variables, today's values as their fallbacks."""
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


def test_the_chat_settings_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "chatprefs.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test chatprefs.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 5 and failed and failed.group(1) == "0"


def test_the_page_loads_both_halves_before_app_js_and_the_stylesheet_reads_the_chats_variables():
    html, app, css = _read("index.html"), _read("app.js"), _read("style.css")
    a = html.index('<script src="/app.js"></script>')
    assert html.index('<script src="/conprefs-ui.js"></script>') < html.index('<script src="/chatprefs.js"></script>') \
        < html.index('<script src="/chatprefs-ui.js"></script>') < a, "after the console's half (its gear's picture, its popover's close)"
    assert "chatGear(" in app and "chatPanel()" in app and "chatLook(" in app
    # only inside a log drawing a chat view (class chatlook): the base rules (and the persona colours' tests on them) stay as they were
    for sel, var, today in ((r"\.log\.chatlook \.msg:is\(\.me, \.ai\)", "--chat-size", "14px"), (r"\.log\.chatlook \.msg\.me", "--chat-me-bg", "#2b3a52"),
                            (r"\.log\.chatlook \.msg\.ai", "--chat-ai-bg", "var(--bg2)"), (r"\.chat \.log\.chatlook", "--chat-bg", "transparent")):
        rule = re.search(sel + r"\s*\{[^}]*\}", css).group(0)
        print(rule)
        assert f"var({var}, {today})" in rule, f"{sel}: the chat's variable, today's value without it: {rule}"
    assert re.search(r"\.log\.chatlook \.msg\.ai\[data-pc\]\s*\{[^}]*var\(--pc-bg, var\(--chat-ai-bg", css), "her own bubble first (CFG-1396)"
