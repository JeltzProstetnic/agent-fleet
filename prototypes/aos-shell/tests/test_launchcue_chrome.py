"""The taskbar icon's loading cue (CFG-1729; the user 2026-12-23: "applications started through the bottom afos taskbar dont get a
loading indication visually on the taskbar icon") in a real headless Chromium, offline, against a test server whose taskbar is a
fake (no Windows, nothing started): a click marks the icon at once; the page reloads the taskbar right after the launch call — the
server dropped its cached list — and the cue ends when the app is reported running; an app that never runs loses its cue at the
timeout (shortened here) with a toast that it did not start."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server
from aos import apps

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
PINNED = [{"group": "pinned", "name": "Notepad", "lnk": "C:\\P\\Notepad.lnk", "target": "C:\\W\\notepad.exe", "folder": "", "icon": ""},
          {"group": "pinned", "name": "Paint", "lnk": "C:\\P\\Paint.lnk", "target": "C:\\W\\mspaint.exe", "folder": "", "icon": ""}]


@pytest.fixture
def afos(tmp_path):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    nope = tmp_path / "nope.sh"
    nope.write_text("exit 1\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(nope), remote_session=str(nope))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    started, lists = [], []

    def lister():   # Notepad runs once it was started; Paint never comes up
        lists.append(len(started))
        run = [{"group": "running", "name": "notepad", "pid": 77, "title": "Untitled - Notepad", "target": "C:\\W\\notepad.exe", "icon": ""}]
        return apps.parse(json.dumps(PINNED + (run if any("C:\\P\\Notepad.lnk" in a for a in started) else [])))
    app.apps = apps.Apps(lister=lister, runner=lambda argv: started.append(argv) or True, front_script="C:\\aos\\app-front.ps1")
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield f"http://127.0.0.1:{httpd.server_address[1]}", started, lists
    httpd.shutdown()


def test_a_taskbar_click_shows_a_loading_cue_until_the_app_runs_or_the_timeout(afos):
    base, started, lists = afos
    r = subprocess.run(["node", os.path.join(HERE, "launchcue.check.mjs")], capture_output=True, text=True, timeout=180,
                       env={**os.environ, "AOS_CUE_BASE": base})
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out))
    assert out["errors"] == [], out["errors"]
    n = out["notepad"]
    assert n["at_click"] is True, "the icon shows the cue the moment it is clicked"
    assert n["cue_look"]["animation"] != "none" and n["cue_look"]["content"] != "none", n["cue_look"]
    assert n["reload_after_launch"] is True, "GET /api/apps right after POST /api/launch"
    assert n["after_reload"] == {"launching": False, "run": True}, "the reload shows it running: the cue is gone"
    assert any(a[-4:-2] == ["-Path", "C:\\P\\Notepad.lnk"] for a in started)
    assert max(lists) >= 1, "the reload asked the (fake) PC again: the cached list was dropped"
    p = out["paint"]
    assert p["at_click"] is True and p["after_reload"] == {"launching": True, "run": False}, "not running yet: the cue stays"
    assert p["after_timeout"] is False and p["toast"] == "Paint did not start", p
