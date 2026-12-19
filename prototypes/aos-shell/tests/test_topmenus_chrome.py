"""CFG-1587 (the user 2026-12-18: "the top bar drop down menus show (are partially covered) behind the browser window, except
for the settings one, all should behave like the settings one and hide the browser first"): in a real headless Chrome against a
test server, every control of the top bar is clicked in turn (none listed here — the check finds them in the bar); whatever it
opens must make the docked website's window step aside first, and closing it must bring the window back."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


@pytest.fixture(scope="module")
def base(tmp_path_factory):
    tmp_path = tmp_path_factory.mktemp("topmenus")
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    nope = tmp_path / "nope.sh"
    nope.write_text("exit 1\n")   # no fleet session is ever asked
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(nope), remote_session=str(nope))
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield f"http://127.0.0.1:{httpd.server_address[1]}"
    httpd.shutdown()


@pytest.fixture(scope="module")
def run(base):
    r = subprocess.run(["node", os.path.join(HERE, "topmenus.check.mjs"), base], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-2000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:4000])
    assert out["errors"] == [], out["errors"]
    return out


def test_cfg1587_every_top_bar_menu_hides_the_docked_window_first_and_brings_it_back_when_closed(run):
    assert run["shown_first"] is True, "the docked window was never shown in the chat"
    menus = [c for c in run["controls"] if c["opened"]]
    labels = [c["label"] for c in menus]
    # the top bar's menus and panels, found by clicking: at least Settings, Jobs, the moon's ▾, the account and the power menu
    assert len(menus) >= 5, f"too few top-bar controls opened anything: {labels}"
    bad = [c for c in menus if not (c["hid"] and c["closed"] and c["back"])]
    assert bad == [], f"these top-bar menus did not hide the docked window first, or it did not come back: {bad}"
    # each control names what it opens (aria-controls) — the one place the docked windows learn of a top-bar menu
    undeclared = [c for c in menus if not set(c["opened"]) <= set(c["controls"])]
    assert undeclared == [], f"these top-bar controls open something they do not name in aria-controls: {undeclared}"
