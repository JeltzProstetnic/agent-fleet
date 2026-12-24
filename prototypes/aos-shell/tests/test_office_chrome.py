"""LibreOffice docked like the browser (CFG-1348) in a real headless Chromium, offline: the Documents widget's office document
opens through POST /api/office into a docked window (a fake Windows helper here: no LibreOffice, no file of his is touched),
gets a button in the chat's tab row, is placed exactly over the slot (the helper is told where, in physical px), hidden on a
tab switch, closed through LibreOffice by its ×; the window gone, the button goes. A pdf opens as before."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server
from aos import office
from aos.version import TITLE
from test_office import FakeDriver

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
DOCS = [{"id": "doc:1", "name": "Angebot Müller.docx", "kind": "word", "app": "Word", "when": "2026-12-07T10:00:00",
         "target": "C:\\Users\\user\\Documents\\Angebot Müller.docx"},
        {"id": "doc:2", "name": "Rechnung.pdf", "kind": "pdf", "app": "Acrobat", "when": "2026-12-07T09:00:00",
         "target": "C:\\Users\\user\\Documents\\Rechnung.pdf"}]


class _Closing(FakeDriver):
    """The fake helper; a close takes the window away, as LibreOffice would once he answered its question."""

    def call(self, cmd):
        r = super().call(cmd)
        if cmd["cmd"] == "close":
            self.windows.pop(cmd["hwnd"], None)
        return r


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
    app.recent = type("R", (), {"list": lambda self: [dict(d) for d in DOCS], "open": lambda self, i, extra=(): True})()
    drv, launched = _Closing(), []
    drv.windows["0x1a"] = "Angebot Müller.docx - LibreOffice Writer"
    app.office = office.Office(drv, launcher=lambda p: launched.append(p) or True, owner_title=TITLE)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield f"http://127.0.0.1:{httpd.server_address[1]}", drv, launched
    httpd.shutdown()


def test_an_office_document_from_the_documents_widget_is_docked_like_the_browser(afos):
    base, drv, launched = afos
    r = subprocess.run(["node", os.path.join(HERE, "office.check.mjs")], capture_output=True, text=True, timeout=180,
                       env={**os.environ, "AOS_OFFICE_BASE": base})
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out))
    assert out["errors"] == [], out["errors"]
    assert out["opened"] == {"op": "open", "id": "doc:1"} and launched == [DOCS[0]["target"]]   # his LibreOffice, his file
    key = out["active"].split(":", 1)[1]
    b = out["button"]
    assert b["key"] == key and b["label"] == "ang" and b["title"].startswith("Angebot Müller.docx") and b["icon"] and b["on"], b
    # placed over the slot: the page sent CSS px + dpr; the helper was told the physical spot (its page at 241,84; frame 7/0/7/7)
    s = out["show"]
    assert s["key"] == key and s["dpr"] == 1 and set(s) >= {"slot", "inner", "at"}, s
    lay = out["layout"]
    assert lay["slot"] == s["slot"] and lay["slot"]["top"] + lay["slot"]["height"] <= lay["bar_top"], (lay, s)
    setpos = [c for c in drv.calls if c["cmd"] == "setpos"][0]
    assert setpos == {"cmd": "setpos", "hwnd": "0x1a", "left": round(241 + s["slot"]["left"] - 7), "top": round(84 + s["slot"]["top"]),
                      "width": round(s["slot"]["width"] + 14), "height": round(s["slot"]["height"] + 7)}, setpos
    assert {"cmd": "adopt", "hwnd": "0x1a", "owner": TITLE} in drv.calls   # owned by AFOS, no animation
    assert {k: v for k, v in out["chat"].items() if k not in ("ui", "send")} == {"text": "summarize this", "page": {"doc": key}}, out["chat"]   # send: the page's id (CFG-1705)
    # his view names the document by its name (CFG-1441 B3, the user: "Name them")
    assert out["chat"]["ui"]["chat"] == "document Angebot Müller.docx", out["chat"]
    assert out["hide"] == {"op": "hide", "key": key} and out["show_again"]["key"] == key
    assert out["close"] == {"op": "close", "key": key} and {"cmd": "close", "hwnd": "0x1a"} in drv.calls
    assert out["gone"] == "gone" and out["active_after"] == out["coordinator"], (out["gone"], out["active_after"])
    assert out["pdf"] == {"id": "doc:2"}, out["pdf"]   # not an office file: opened as before
