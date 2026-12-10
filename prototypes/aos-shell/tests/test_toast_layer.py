"""The notice spot is above the taskbar mirror and topmost (the DEV 2026-12-04 ~02:3x: "i assume when i click a not yet
implemented feature the partial orange thing i see is covered by the taskbar", "but topmost, not behind taskbar").
Measured in a real headless Chrome against a test server, offline."""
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


@pytest.fixture
def base(tmp_path):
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


def test_a_toast_sits_above_the_taskbar_and_nothing_covers_it(base):
    r = subprocess.run(["node", os.path.join(HERE, "toast.check.mjs"), base], capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stderr[-1500:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(out)
    assert out["visible"] is True, out
    toast_bottom, bar_top = out["toast"][1], out["taskbar"][0]
    assert toast_bottom <= bar_top, f"toast bottom {toast_bottom} reaches into the taskbar (top {bar_top})"
    assert all(out["topmost"]), f"something covers the toast at centre/corners: {out['topmost']}"
    assert out["errors"] == [], out
