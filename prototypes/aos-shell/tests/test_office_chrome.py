"""The embedded office (CFG-1507 C3; the owner's Q-1507-RETIRE "Yes to both") in a real headless Chromium, offline: the Documents
widget's office document opens through POST /api/office-doc as a tab of the chat (the presentation widget: none flagged, no browser
widget on this desk — the chat), its editor a fake Collabora Online (tests/fake_editor.py) in an iframe loaded from the office
listener's origin: sandboxed, the SDK's form post with the token, the WOPI postMessage handshake; its scripts can neither read the
page nor call /api as it. The chat line names the document; another tab hides the frame without reloading it; × saves and closes
through the editor, then the record. A pdf opens as before. With the office not configured the click shows the one-line notice
and asks neither the desktop dock nor the PC's app. No LibreOffice is started: the dock is a spy."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import fake_editor
import server
from aos import office, officeproxy
from aos.version import TITLE
from test_office import FakeDriver

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
NAME = "Angebot Müller.docx"


@pytest.fixture
def afos(tmp_path):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    nope = tmp_path / "nope.sh"
    nope.write_text("exit 1\n")
    inbox = tmp_path / ".local" / "state" / "afos" / "inbox"   # a root the embedded office may open (afos-remote.sh's put)
    inbox.mkdir(parents=True)
    docx = inbox / NAME
    docx.write_bytes(b"PK\x03\x04 angebot")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, wopi_port=0, office_port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(nope), remote_session=str(nope))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    docs = [{"id": "doc:1", "name": NAME, "kind": "word", "app": "Word", "when": "2026-12-07T10:00:00", "target": str(docx)},
            {"id": "doc:2", "name": "Rechnung.pdf", "kind": "pdf", "app": "Acrobat", "when": "2026-12-07T09:00:00", "target": "C:\\Users\\user\\Documents\\Rechnung.pdf"}]
    app.recent = type("R", (), {"list": lambda self: [dict(d) for d in docs], "open": lambda self, i, extra=(): True})()
    launched, closed = [], []
    app.office = office.Office(FakeDriver(), launcher=lambda p: launched.append(p) or True, owner_title=TITLE)   # the retired dock: a spy
    close0 = app.officedocs.close
    app.officedocs.close = lambda fid: closed.append(fid) or close0(fid)   # what the server was really asked to close
    fake = fake_editor.start()
    osrv = fake_editor.embed(app, httpd, fake)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "app": app, "fake": fake, "office": osrv.server_address[1], "launched": launched, "docx": docx,
           "closed": closed}
    httpd.shutdown()
    osrv.shutdown()
    fake.shutdown()


def _run(base, phase="on"):
    r = subprocess.run(["node", os.path.join(HERE, "office.check.mjs")], capture_output=True, text=True, timeout=180,
                       env={**os.environ, "AOS_OFFICE_BASE": base, "AOS_OFFICE_PHASE": phase})
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out)[:6000])
    assert out["errors"] == [], out["errors"]
    return out


def test_an_office_document_from_the_documents_widget_opens_in_the_embedded_office_tab(afos):
    out = _run(afos["base"])
    assert out["opened"]["op"] == "open" and out["opened"]["id"] == "doc:1", out["opened"]
    key = out["active"].split(":", 1)[1]
    b = out["button"]
    assert b["key"] == key and b["label"] == "ang" and b["title"].startswith(NAME) and b["icon"] and b["on"], b
    # the frame: laid over the slot, sandboxed (never top navigation), in the office listener's origin — not the page's
    f = out["frame"]
    assert f and out["slot"] and all(abs(f["rect"][k] - out["slot"][k]) <= 2 for k in ("left", "top", "width", "height")), (f, out["slot"])
    assert out["slot"]["top"] + out["slot"]["height"] <= out["bar_top"], "the slot ends above the input box"
    assert "allow-same-origin" in f["sandbox"] and "allow-scripts" in f["sandbox"] and "allow-forms" in f["sandbox"] and "allow-top-navigation" not in f["sandbox"], f
    assert out["officeOrigin"] == f"http://127.0.0.1:{afos['office']}" and out["officeOrigin"] != out["pageOrigin"]
    i = out["inside"]
    assert i and i["origin"] == out["officeOrigin"], i
    assert i["parentDom"] == "blocked", "the editor cannot read the AFOS page"
    assert i["apiPost"] == "blocked" and i["apiGet"] == "blocked", "the editor cannot call /api as the page (a foreign origin: CORS lets it read nothing)"
    assert "x" not in afos["closed"], "the frame's JSON POST never reached the server (the preflight it needs is not answered)"
    assert all(r["state"].startswith("failed") for r in out["frameReqs"] if r["method"] == "POST"), out["frameReqs"]
    assert i["storage"] == "ok", "its own origin: the editor's preferences persist"
    assert i["tlen"] > 20 and i["ttl"].isdigit() and afos["fake"].box["tokens"] == [i["tlen"]], "the SDK's form post carried the token in the body"
    assert [m for _, m in i["got"]] == ["Host_PostmessageReady"] and i["got"][0][0] == out["pageOrigin"], i["got"]
    assert i["posted"] == ["Frame_Ready", "Document_Loaded"], i["posted"]
    assert out["note"] and (out["note"]["hidden"] or out["note"]["text"] == ""), "the loading note ends at Document_Loaded"
    # his line below the document names it (CFG-1441 B3, the user: "Name them")
    assert {k: v for k, v in out["chat"].items() if k not in ("ui", "send")} == {"text": "summarize this", "page": {"doc": key}}, out["chat"]
    assert out["chat"]["ui"]["chat"] == f"document {NAME}", out["chat"]
    assert out["cleared"] == "cleared", "the line left the box once it was in the queue (CFG-1375)"
    # another tab: the frame is hidden, kept, never reloaded; the button shows it again
    assert out["hidden"] is True and out["frames_kept"] == 1 and out["shown_again"] is True and out["reloaded"] == 1, out
    # ×: Action_Save and Action_Close reached the editor before the record was closed; then everything of it is gone
    assert out["editor_got"][-2:] == ["Action_Save", "Action_Close"], out["editor_got"]
    assert out["close"] == {"op": "close", "id": key, "t": out["close"]["t"]} and out["close"]["t"] >= out["closeSeenAt"] - 100, "the editor saved first"
    assert afos["closed"] == [key]
    assert out["gone"] == "gone" and out["frame_gone"] == "gone" and out["active_after"] == out["coordinator"], (out["gone"], out["frame_gone"], out["active_after"])
    assert afos["app"].wopi.view() == [], "the record is closed on the server"
    assert out["pdf"] == {"id": "doc:2"}, out["pdf"]   # not an office file: opened as before
    assert "/api/office" not in [p for p, _ in out["posts"]] and afos["launched"] == [], "the desktop dock was never asked (Q-1507-RETIRE)"


def test_with_the_office_not_running_the_click_shows_the_notice_and_never_the_desktop_libreoffice(afos):
    app = afos["app"]
    app.code = app.officedocs.code = officeproxy.Code("")   # AOS_OFFICE_URL unset
    out = _run(afos["base"], "off")
    assert out["opened"] == {"op": "open", "id": "doc:1", "t": out["opened"]["t"]}
    assert out["note"] and out["note"].startswith("Embedded office not running — ") and NAME in out["note"], out["note"]
    assert not out["active"].startswith("office:") and out["buttons"] == 0, out
    assert [p for p, _ in out["posts"] if p in ("/api/office", "/api/open")] == [] and afos["launched"] == [], out["posts"]


def test_office_token_expiring_is_renewed_in_the_frame_and_an_expired_one_keeps_the_frame_until_a_second_close(afos):
    """C3 review finding 2: App_TokenExpiring → op renew, the fresh token into the running editor by Reset_Access_Token (to the
    office origin only); App_TokenExpired → the frame stays shown with the notice (his edits reachable through the editor's own
    Download as), the first × closes nothing and asks Action_Save of no one, the second one closes the record."""
    out = _run(afos["base"], "expiry")
    key = out["key"]
    assert out["renew"] == {"op": "renew", "id": key, "t": out["renew"]["t"]}, out["renew"]
    r = out["reset"]
    assert r and r["origin"] == afos["base"] and r["tlen"] > 20 and r["ttl"].isdigit(), r
    assert out["frameShown"] is True, "an expired session keeps its editor shown"
    assert out["expiredNote"] and "expired" in out["expiredNote"], out["expiredNote"]
    first = out["afterFirstX"]
    assert first["closes"] == 0 and first["button"] and first["frame"], first
    assert first["note"] and "again" in first["note"], first["note"]
    assert "Action_Save" not in first["editorGot"] and "Action_Close" not in first["editorGot"], first["editorGot"]
    assert out["close"] == {"op": "close", "id": key, "t": out["close"]["t"]} and out["gone"] == "gone", (out["close"], out["gone"])
    assert afos["closed"] == [key] and afos["app"].wopi.view() == []
