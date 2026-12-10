"""Every surface that carries the AFOS version must agree with aos/version.py — if any disagrees, docking silently stops
finding the AFOS window (CFG-1328)."""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

from aos.version import VERSION, TITLE   # noqa: E402


def _html():
    with open(os.path.join(ROOT, "static", "index.html")) as f:
        return f.read()


def test_index_title():
    """The HTML <title> must equal TITLE exactly."""
    html = _html()
    m = re.search(r"<title>(.*?)</title>", html)
    assert m is not None, "no <title> in index.html"
    assert m.group(1) == TITLE, f"<title> is {m.group(1)!r}, expected {TITLE!r}"


def test_index_header_version():
    """The visible version text in the header is the release label VERSION (CFG-1327: "alpha 0.1")."""
    html = _html()
    m = re.search(r"<small>(.*?)</small>", html)
    assert m is not None, "no <small> version text in index.html"
    assert m.group(1) == VERSION, f"header version is {m.group(1)!r}, expected {VERSION!r}"


def test_release_label():
    """CFG-1327 S1 (UN-131): the public release is AFOS alpha 0.1."""
    assert (VERSION, TITLE) == ("alpha 0.1", "AFOS alpha 0.1")


def test_dock_owner_default():
    from aos import dock
    assert dock.OWNER_DEFAULT == TITLE, f"dock.OWNER_DEFAULT is {dock.OWNER_DEFAULT!r}, expected {TITLE!r}"


def test_office_owner():
    from aos import office
    assert office.OWNER == TITLE, f"office.OWNER is {office.OWNER!r}, expected {TITLE!r}"


def test_dock_owner_ps1():
    path = os.path.join(ROOT, "tools", "dock-owner.ps1")
    with open(path) as f:
        text = f.read()
    # The param line: $Owner = "AFOS 0.1" or similar
    m = re.search(r'\$Owner\s*=\s*"([^"]*)"', text)
    assert m is not None, "no $Owner default in dock-owner.ps1"
    assert m.group(1) == TITLE, f"dock-owner.ps1 $Owner default is {m.group(1)!r}, expected {TITLE!r}"


def test_afos_content_ps1():
    path = os.path.join(ROOT, "tools", "afos-content.ps1")
    with open(path) as f:
        text = f.read()
    m = re.search(r'\$Owner\s*=\s*"([^"]*)"', text)
    assert m is not None, "no $Owner default in afos-content.ps1"
    assert m.group(1) == TITLE, f"afos-content.ps1 $Owner default is {m.group(1)!r}, expected {TITLE!r}"
