"""static/pubauth.js and static/login.js (CFG-1302 S4) are tested with node's own runner; this wrapper runs pubauth.test.mjs
inside the pytest suite and checks the wiring: index.html loads pubauth.js right after quiet.js (before any poll runs), the
login page has the ids login.js draws into and loads phone.js, pubauth.js and login.js in that order, the runtime half locks
on visibilitychange and turns a 401 into the lock screen, and both scripts parse as classic scripts."""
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


def test_the_pubauth_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "pubauth.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test pubauth.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 8 and failed and failed.group(1) == "0"


def test_both_scripts_parse_as_classic_scripts():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    for name in ("pubauth.js", "login.js"):
        r = subprocess.run([node, "--check", os.path.join(STATIC, name)], capture_output=True, text=True, timeout=60)
        assert r.returncode == 0, (name, r.stderr[-2000:])


def test_the_page_loads_pubauth_first_and_the_login_page_is_wired():
    html = _read("index.html")
    assert html.index('<script src="/quiet.js"></script>') < html.index('<script src="/pubauth.js"></script>') < html.index('<script src="/build.js"></script>'), \
        "pubauth.js wraps fetch before any poll runs"
    login = _read("login.html")
    for needle in ('id="login-go"', 'id="login-note"', 'id="login-why"', '<meta name="viewport"'):
        assert needle in login, needle
    assert login.index('<script src="/phone.js"></script>') < login.index('<script src="/pubauth.js"></script>') < login.index('<script src="/login.js"></script>')
    assert "<script>" not in login, "no inline script: the page's CSP forbids it"
    js = _read("pubauth.js")
    assert 'document.addEventListener("visibilitychange"' in js and 'navigator.sendBeacon("/auth/lock"' in js, "the phone locks behind another app (Q-1302-8)"
    assert "Pubauth.needsVerify(r.status)" in js and 'rawFetch("/auth/me")' in js, "a 401 is the lock screen; /auth/me says whether this page is public"
    assert 'location.replace("/login")' in js
    # INF-259 M3(c), Q-M3C: a 401 with reverify — the high-impact verb after 15 min — is one passkey touch and the same request once more
    assert "if (await Pubauth.isReverify(r)) return (await verify()) ? rawFetch(...args) : r;" in js
    lg = _read("login.js")
    assert "navigator.credentials.create({ publicKey: Pubauth.createOptions(ch) })" in lg and "navigator.credentials.get({ publicKey: Pubauth.getOptions(ch) })" in lg
    assert '"/auth/register" : "/auth/login"' in lg and "Pubauth.enrolToken(location.hash)" in lg
