"""CFG-1697 (the user 2026-12-23 00:1x: "every time i change tab in the main chat widget the people widget rebuilds slowly and
visibly"): a click on another tab of the chat redraws the chat alone — People and every other widget stay the same DOM nodes —
and the chat shows the tab clicked. Measured by tests/tabswitch.check.mjs in a real headless Chrome on tests/perf_idle.py's
fixture desk (eight live sessions, offline)."""
import json
import os
import shutil
import subprocess

import pytest

import perf_idle

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


@pytest.fixture
def desk(tmp_path, monkeypatch):
    d = perf_idle.start(tmp_path, "tiny", monkeypatch)
    yield d
    d["stop"]()


def test_a_chat_tab_switch_redraws_the_chat_alone_cfg_1697(desk):
    r = subprocess.run(["node", os.path.join(HERE, "tabswitch.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:4000])
    assert out["errors"] == [], out["errors"]
    assert out["peopleBefore"] and out["target"], ("the fixture desk shows People and a second chat tab", out)
    assert out["after"]["rebuilt"] == [], ("widgets rebuilt by a chat tab switch", out["after"]["rebuilt"])
    assert out["after"]["peopleKept"], "People is the same node after the switch"
    assert out["logTab"] == out["target"], ("the chat shows the tab clicked", out["logTab"], out["target"])
    assert [t["tab"] for t in out["tabsAfter"] if t["on"]] == [out["target"]], out["tabsAfter"]


def test_the_quiet_reload_redraws_only_what_moved_cfg_1697(desk):
    """Measured on the live Z8 2026-12-22 23:35-23:45: the 60-s quiet reload's signature moved in 9 of 10 minutes — the projects'
    counters and the echo of the page's own tab switch — and each time the whole desk (People included) was rebuilt."""
    r = subprocess.run(["node", os.path.join(HERE, "quietload.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:3000])
    assert out["errors"] == [], out["errors"]
    assert out["projects"] == ["projects"], ("a project's counters moved: the Projects widget alone", out["projects"])
    assert out["projectsText"] is True, "and it shows the new value"
    assert out["activeTab"] == [], ("the echo of a tab switch redraws nothing", out["activeTab"])
    assert "people" in out["person"], ("anything else still redraws the desk", out["person"])
