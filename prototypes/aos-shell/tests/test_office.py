"""LibreOffice docked like the browser (CFG-1348, the DEV 2026-12-07: "also make my libreoffice integrate the same way as chrome does
now, whenever i open a office document from the documents widget"). aos/office.py opens an office document from the
Documents widget in the user's Windows LibreOffice (their normal profile), finds its window, and docks it like the browser: a button
in the chat's tab row, placed exactly over the chat area between the tab row and the input, owned by AFOS, hidden on a tab
switch, following moves; closing the window (or the document) removes its button; several documents, several buttons.
Windows does the window work through a persistent helper (tools/office-dock.ps1, one JSON line per command); here it is a
fake driver — the real LibreOffice and helper are proven live by the DEV. No file of the user's is opened, altered or saved here."""
import io
import json
import os
import threading
import urllib.error
import urllib.request

import pytest

import server
from aos import office
from aos.version import TITLE

SLOT = {"left": 571.02, "top": 151, "width": 1539.98, "height": 1036}
GEO = {"slot": SLOT, "inner": {"width": 3171, "height": 1307}, "at": {"x": -7, "y": 0}, "dpr": 1}
DOCX = "C:\\Users\\user\\Documents\\Angebot Müller.docx"


class FakeDriver:
    """What tools/office-dock.ps1 answers: windows by title, the AFOS page and a window's frame, placements."""

    def __init__(self):
        self.calls, self.windows, self.finds = [], {}, 0   # hwnd → title

    def call(self, cmd):
        self.calls.append(cmd)
        c = cmd["cmd"]
        if c == "find":
            self.finds += 1
            if self.finds < 2:   # LibreOffice takes a moment
                return {"ok": True, "windows": []}
            return {"ok": True, "windows": [{"hwnd": h, "title": t} for h, t in self.windows.items() if t.startswith(cmd["prefix"])]}
        if c == "measure":   # physical px: the AFOS page at 241,84; the LibreOffice window's rect and DWM's visible frame of it
            return {"ok": True, "page": {"left": 241, "top": 84, "width": 3171, "height": 1307},
                    "window": {"left": 100, "top": 100, "width": 1000, "height": 800},
                    "frame": {"left": 107, "top": 100, "width": 986, "height": 793}}
        if c == "setpos":
            return {"ok": True, "actual": {k: cmd[k] for k in ("left", "top", "width", "height")}}
        if c == "alive":
            return {"ok": True, "windows": {h: self.windows.get(h) for h in cmd["hwnds"]}}
        return {"ok": True}


def _office(tmp_path, driver=None, launched=None):
    launched = launched if launched is not None else []
    d = driver or FakeDriver()
    o = office.Office(d, launcher=lambda path: launched.append(path) or True, owner_title=TITLE,
                      spawn=lambda f: f(), sleep=lambda s: None)
    return o, d, launched


def test_which_documents_are_office_documents():
    for name in ("a.docx", "B.XLSX", "c.pptx", "d.odt", "e.ods", "f.odp", "g.doc", "h.xls", "i.ppt", "j.rtf", "k.csv", DOCX):
        assert office.is_office(name), name
    for name in ("a.pdf", "b.txt", "c.md", "d.png", "noext", "", None):
        assert not office.is_office(name), name


def test_where_the_window_goes_in_physical_pixels_frame_around():
    """The AFOS page's own window (measured, physical px) + the slot × devicePixelRatio (CSS px → physical px exactly: dpr
    is the page zoom × the monitor's scale), the LibreOffice window's invisible frame (its rect against DWM's visible frame)
    added around — so its visible frame is the slot."""
    page = {"left": 241, "top": 84, "width": 3171, "height": 1307}
    t = office.target(page, SLOT, 1, [7, 0, 7, 7])
    assert t == {"left": round(241 + 571.02 - 7), "top": 84 + 151, "width": round(1539.98 + 14), "height": 1036 + 7}, t
    t2 = office.target({"left": 301, "top": 105, "width": 3964, "height": 1634}, SLOT, 1.25, [9, 0, 9, 9])   # 125 %
    assert t2 == {"left": round(301 + 571.02 * 1.25 - 9), "top": round(105 + 151 * 1.25), "width": round(1539.98 * 1.25 + 18), "height": round(1036 * 1.25 + 9)}
    assert office.frame_insets({"left": 100, "top": 100, "width": 1000, "height": 800}, {"left": 107, "top": 100, "width": 986, "height": 793}) == [7, 0, 7, 7]
    assert office.frame_insets({"left": 100, "top": 100, "width": 1000, "height": 800}, None) == [0, 0, 0, 0]


def test_open_launches_libreoffice_finds_its_window_owns_it_and_gives_it_a_button(tmp_path):
    o, d, launched = _office(tmp_path)
    d.windows["0x1a"] = "Angebot Müller.docx - LibreOffice Writer"
    r = o.open(DOCX)
    assert r == {"ok": True, "key": "lo-1"}
    assert launched == [DOCX]   # his normal LibreOffice, his file — nothing written
    adopt = [c for c in d.calls if c["cmd"] == "adopt"]
    assert adopt == [{"cmd": "adopt", "hwnd": "0x1a", "owner": TITLE}]   # owned by AFOS, no animation, hidden until shown
    assert o.view() == [{"key": "lo-1", "name": "Angebot Müller.docx", "ready": True}]
    d.windows["0x2b"] = "Kalkulation.xlsx - LibreOffice Calc"
    assert o.open("C:\\x\\Kalkulation.xlsx")["key"] == "lo-2"   # several documents, several buttons
    assert [x["key"] for x in o.view()] == ["lo-1", "lo-2"]
    again = o.open(DOCX)   # the same document again: LibreOffice brings its window forward — the same button
    assert again == {"ok": True, "key": "lo-1"} and len(o.view()) == 2
    for bad in ("C:\\x\\a.pdf", "", None, 5):
        assert o.open(bad)["ok"] is False, bad


def test_a_window_that_never_comes_is_dropped(tmp_path):
    d = FakeDriver()
    o, _, _ = _office(tmp_path, driver=d)
    r = o.open("C:\\x\\never.odt")
    assert r["ok"] is True and o.view() == [], o.view()   # looked for, not found: no button stays


def test_show_places_hide_hides_close_asks_libreoffice_and_every_placement_is_logged(tmp_path):
    lines = []
    o, d, _ = _office(tmp_path)
    o.log = lines.append
    d.windows["0x1a"] = "Angebot Müller.docx - LibreOffice Writer"
    o.open(DOCX)
    st, r = o.op({"op": "show", "key": "lo-1", **GEO})
    assert (st, r) == (200, {"ok": True})
    setpos = [c for c in d.calls if c["cmd"] == "setpos"][-1]
    assert setpos == {"cmd": "setpos", "hwnd": "0x1a", "left": 805, "top": 235, "width": 1554, "height": 1043}, setpos
    assert lines[-1]["kind"] == "office-geom" and lines[-1]["target"] == {"left": 805, "top": 235, "width": 1554, "height": 1043}
    assert "Angebot" not in json.dumps(lines) and "docx" not in json.dumps(lines)   # numbers only
    assert o.op({"op": "hide", "key": "lo-1"}) == (200, {"ok": True}) and d.calls[-1] == {"cmd": "hide", "hwnd": "0x1a"}
    assert o.op({"op": "close", "key": "lo-1"}) == (200, {"ok": True}) and d.calls[-1] == {"cmd": "close", "hwnd": "0x1a"}   # LibreOffice asks to save
    for bad in ({"op": "show", "key": "lo-9", **GEO}, {"op": "show", "key": "lo-1", **GEO, "dpr": 0},
                {"op": "show", "key": "lo-1", **GEO, "slot": {"left": 1}}, {"op": "nope", "key": "lo-1"}, "x"):
        assert o.op(bad)[0] == 400, bad


def test_a_closed_window_or_document_takes_its_button_and_a_reused_window_is_let_go(tmp_path):
    o, d, _ = _office(tmp_path)
    d.windows.update({"0x1a": "Angebot Müller.docx - LibreOffice Writer", "0x2b": "Kalkulation.xlsx - LibreOffice Calc"})
    o.open(DOCX)
    o.open("C:\\x\\Kalkulation.xlsx")
    del d.windows["0x1a"]                         # he closed the Writer window
    d.windows["0x2b"] = "LibreOffice"             # he closed the document: the window shows the Start Center now
    o.refresh(force=True)
    assert o.view() == []
    assert {"cmd": "release", "hwnd": "0x2b"} in d.calls   # the window he still has is his again: unowned, where it is


def test_the_line_typed_below_a_document_names_it(tmp_path):
    o, d, _ = _office(tmp_path)
    d.windows["0x1a"] = "Angebot Müller.docx - LibreOffice Writer"
    o.open(DOCX)
    assert o.page_line({"doc": "lo-1"}) == f"[AFOS: he is looking at the document Angebot Müller.docx in LibreOffice ({DOCX})]"
    for bad in ({"doc": "lo-9"}, {"doc": 1}, None, "x"):
        assert o.page_line(bad) is None


class FakeProc:
    """A persistent helper process: stdin lines in, one stdout line per command out."""

    def __init__(self, answers):
        self.stdin, self.answers, self.alive = io.StringIO(), list(answers), True

    @property
    def stdout(self):
        return self

    def readline(self):
        return (json.dumps(self.answers.pop(0)) + "\n") if self.answers else ""

    def poll(self):
        return None if self.alive else 1


def test_the_driver_speaks_one_json_line_each_way_and_starts_the_helper_from_a_windows_cwd():
    started = []
    proc = FakeProc([{"ok": True, "windows": []}, {"ok": True}])

    def popen(argv, cwd):
        started.append((argv, cwd))
        return proc
    dr = office.Driver("/x/tools/office-dock.ps1", popen=popen, winpath=lambda p: "C:\\x\\tools\\office-dock.ps1")
    assert dr.call({"cmd": "find", "prefix": "a.docx"}) == {"ok": True, "windows": []}
    assert dr.call({"cmd": "hide", "hwnd": "0x1"}) == {"ok": True}
    assert started == [(["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
                         "C:\\x\\tools\\office-dock.ps1"], "/mnt/c")]   # once: a persistent process, never \\wsl.localhost
    sent = [json.loads(x) for x in proc.stdin.getvalue().splitlines()]
    assert sent == [{"cmd": "find", "prefix": "a.docx"}, {"cmd": "hide", "hwnd": "0x1"}]
    assert dr.call({"cmd": "hide", "hwnd": "0x1"})["ok"] is False   # the helper said nothing: an error, not a hang
    src = open(os.path.join(os.path.dirname(office.__file__), "..", "tools", "office-dock.ps1"), encoding="utf-8").read()
    for needle in ("SALFRAME", "SetWindowPos", "SWP_NOACTIVATE", "GWLP_HWNDPARENT", "DWMWA_TRANSITIONS_FORCEDISABLED",
                   "DWMWA_EXTENDED_FRAME_BOUNDS", "WM_CLOSE", "SW_HIDE", "Chrome_RenderWidgetHostHWND", "ReadLine"):
        assert needle in src, needle


# ---- the server's door ------------------------------------------------------------------------------------------------------
@pytest.fixture
def afos(tmp_path):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(tmp_path / "nope.sh"))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield httpd.server_address[1], app
    httpd.shutdown()


def _post(port, path, body):
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def test_the_documents_widget_opens_office_files_in_libreoffice_only_where_there_is_a_driver(afos):
    port, app = afos
    assert app.office.driver is None   # a test copy never starts LibreOffice
    app.recent = type("R", (), {"list": lambda self: [{"id": "doc:1", "name": "Angebot Müller.docx", "target": DOCX},
                                                       {"id": "doc:2", "name": "x.pdf", "target": "C:\\x.pdf"}]})()
    assert _post(port, "/api/office", {"op": "open", "id": "doc:1"}) == (200, {"ok": False, "fallback": True})   # no driver: as before
    launched = []
    app.office = office.Office(FakeDriver(), launcher=lambda p: launched.append(p) or True, owner_title=TITLE,
                               spawn=lambda f: f(), sleep=lambda s: None)
    app.office.driver.windows["0x1a"] = "Angebot Müller.docx - LibreOffice Writer"
    assert _post(port, "/api/office", {"op": "open", "id": "doc:2"}) == (200, {"ok": False, "fallback": True})   # not an office file
    assert _post(port, "/api/office", {"op": "open", "id": "doc:1"}) == (200, {"ok": True, "key": "lo-1"})
    assert launched == [DOCX]
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/dock", timeout=10) as r:
        assert json.loads(r.read())["docs"] == [{"key": "lo-1", "name": "Angebot Müller.docx", "ready": True}]
    assert _post(port, "/api/office", {"op": "show", "key": "lo-1", **GEO}) == (200, {"ok": True})
