"""CFG-1689 + CFG-1678 in a real headless Chrome (tests/central.check.mjs), offline. The user 2026-12-22, verbatim: "make sure you
atempt to open pdfs and all review content in the central website/bhrowser widget. thats the presentation surface of the mixed
desktop, which is why youtube usually runs there"; Q-1689-TAB "New tab, shown" — CFG-1753's Q-1753-BG replaced it for an open
he did not ask for (no words): a background tab, YouTube stays shown, the focus stays; Q-1689-FOCUS: taking the keyboard focus is
tolerated for now, the chat tab he is in never switches; Q-1678-WHERE "Into the browser widget" (the Z8 browser's controls sat in
the Coordinator chat's tab row and looked like broken tabs). A test server with a browser widget on the desk; the docked windows
and the Z8 browser are fakes in the page (nothing of the user's opens anywhere). Screenshots: cfg1689-central-pdf.png and
cfg1689-central-z8.png to $CFG1689_SHOTS (default: the system temp dir)."""
import json
import os
import subprocess
import tempfile
import threading

import pytest

import server
from test_dialog_round import FS_STUB
from test_night_server import _exe
from test_qcard_chrome import CHROME, HERE

pytestmark = pytest.mark.skipif(not os.path.exists(CHROME), reason="full Chrome needed")
PDF = b"%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n"


@pytest.fixture
def desk(tmp_path, monkeypatch):   # test_websend_chrome's desk, the app at hand
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", FS_STUB)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\nwaity: idle, pid 14, context 30 %\n")
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| waity | P1 | — | `~/w` | x | w | code | active | n |\n")
    for d in ("c", "w"):
        (tmp_path / d).mkdir()
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "idle", "sessionId": f"s-{pid}"}
    app.transcript_for = lambda pid: None
    app.home = lambda: {"automation": {"connected": False, "note": "not here"}, "devices": []}
    app.hands.connected = lambda *a, **k: True   # a browser is paired (the page's mirror of it is a fake)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"port": httpd.server_address[1], "app": app, "tmp": tmp_path}
    httpd.shutdown()


def test_cfg1689_a_sessions_pdf_is_a_new_shown_website_in_the_browser_widget_and_the_z8_lives_there_too(desk):
    port, tmp = desk["port"], desk["tmp"]
    base = f"http://localhost:{port}"
    pdf, pdf2 = tmp / "UX-RATIONALE.pdf", tmp / "second.pdf"
    for f in (pdf, pdf2):
        f.write_bytes(PDF)
    shots = os.environ.get("CFG1689_SHOTS", tempfile.gettempdir())
    os.makedirs(shots, exist_ok=True)
    base = f"http://localhost:{port}"   # the page's origin is NOT AFOS's loopback address the Z8 browser gets
    r = subprocess.run(["node", os.path.join(HERE, "central.check.mjs"), base, str(pdf), str(pdf2), shots],
                       capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    pane = out["pane"]
    # CFG-1678: nothing of the Z8 browser in a chat tab row; its tabs, "Z8 +" and the switch in the browser widget's header
    assert out["z8_in_chat"] == [] and out["z8_in_chatw"] == [], (out["z8_in_chat"], out["z8_in_chatw"])
    assert out["z8_in_pane"] == ["z8-tab:21", "z8-tab:22", "z8-add:Z8 +", "z8-switch:new: PC"], out["z8_in_pane"]
    # CFG-1753 (Q-1753-BG): a PDF the session opened on its own — parked as a background tab in the widget: no window opened,
    # nothing hidden, YouTube still the lit and shown one, the keyboard focus and his chat tab where they were; a quiet notice
    assert out["bg_answer"] == {"ok": True, "place": pane, "kind": "web"}, out["bg_answer"]
    assert len(out["bg_park"]) == 1 and out["bg_park"][0][0] == pane and out["bg_park"][0][2] == "UX-RATIONALE.pdf", out["bg_park"]
    assert out["bg_park"][0][1].startswith(base + "/open/") and out["bg_park"][0][1].endswith("/UX-RATIONALE.pdf"), out["bg_park"]
    assert out["bg_open"] == [], "nothing opened, nothing stepped aside: " + repr(out["bg_open"])
    assert out["bg_sites"] == [["10", True], ["bg:UX-RATIONALE.pdf", False]], out["bg_sites"]
    assert out["bg_shown"] == 10, out["bg_shown"]
    assert out["bg_active"] == out["active_before"] and out["bg_focus"] == out["focus_before"], (out["bg_active"], out["bg_focus"])
    assert out["bg_toast"] and "UX-RATIONALE.pdf" in out["bg_toast"], out["bg_toast"]
    # his click on it: reopened there (open {restore}) — shown then, because he asked
    assert len(out["bg_click"]) == 1 and out["bg_click"][0][0] == pane and out["bg_click"][0][1], out["bg_click"]
    # CFG-1689: a PDF he asked for — the browser widget, a NEW website there by this page's origin, lit; YouTube's stays; chat tab unchanged
    assert out["answer"] == {"ok": True, "place": pane, "kind": "web"}, out["answer"]
    assert len(out["pc_open"]) == 1 and out["pc_open"][0][0] == pane, out["pc_open"]
    assert out["pc_open"][0][1].startswith(base + "/open/") and out["pc_open"][0][1].endswith("/UX-RATIONALE.pdf"), out["pc_open"]
    assert out["served"] == [200, "application/pdf"], out["served"]
    assert out["sites"] == [["10", False], ["11", True]], out["sites"]
    assert out["active_after"] == out["active_before"], (out["active_before"], out["active_after"])
    # the switch on Z8: AFOS's own loopback address (not the page's origin), the video in the widget, the chat tab unchanged
    assert out["switch"] == "new: Z8"
    assert out["answer2"] == {"ok": True, "place": pane}, out["answer2"]
    assert len(out["z8_open"]) == 1 and out["z8_open"][0].startswith(f"http://127.0.0.1:{port}/open/") and out["z8_open"][0].endswith("/second.pdf"), out["z8_open"]
    assert out["z8_video"] and out["z8_video"] > 200, out["z8_video"]
    assert out["active_z8"] == out["active_before"] and out["z8_in_chat2"] == [], (out["active_z8"], out["z8_in_chat2"])
    # the widget's own website clicked: the video goes, the slot for its window is back
    assert out["back"] == {"on": None, "video": False, "slot": True}, out["back"]
