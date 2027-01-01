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
            prefix, suffix = cmd.get("prefix") or "", cmd.get("suffix") or ""   # suffix (CFG-1469): "<x> - LibreOffice Writer", or the Start Center's bare "LibreOffice"
            return {"ok": True, "windows": [{"hwnd": h, "title": t} for h, t in self.windows.items()
                                            if (t == prefix or t.startswith(prefix + " - ") or not prefix) and (not suffix or t == suffix or t.endswith(" - " + suffix))]}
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
    assert o.view() == [{"key": "lo-1", "name": "Angebot Müller.docx", "ready": True, "module": "writer", "place": "chat"}]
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


# ---- CFG-1469 (the user 2026-12-12: "starting chrome or libreoffice apps through our duplicated taskbar should also launch the
# windows in the primary chat widget" / "plus must have a menu item 'office document' with calc and writer etc as submenu entries"):
# a NEW blank document of a kind, docked in a place; a docked window of that app found again; a saved-as window keeps its button ----
def test_new_starts_that_libreoffice_app_blank_and_adopts_the_window_that_came_for_it(tmp_path):
    o, d, launched = _office(tmp_path)
    d.windows["0x9"] = "Untitled 1 - LibreOffice Writer"   # his own Writer window from before: not AFOS's, never adopted
    d.windows["0x1a"] = "Angebot Müller.docx - LibreOffice Writer"
    o.open(DOCX)
    starts = []
    o.launcher_new = lambda module: starts.append(module) or d.windows.__setitem__("0x3c", "Untitled 2 - LibreOffice Writer") or True
    r = o.new("writer", "chatw-1")
    assert r == {"ok": True, "key": "lo-2", "name": "Untitled 2"} and starts == ["writer"], r
    finds = [c for c in d.calls if c["cmd"] == "find"]
    assert finds[-1] == {"cmd": "find", "prefix": "", "suffix": "LibreOffice Writer"}, finds[-1]
    adopt = [c["hwnd"] for c in d.calls if c["cmd"] == "adopt"]
    assert adopt == ["0x1a", "0x3c"], f"the window that came AFTER the start, never his older Untitled 1: {adopt}"
    assert o.view()[-1] == {"key": "lo-2", "name": "Untitled 2", "ready": True, "module": "writer", "place": "chatw-1"}
    assert o.find_module("writer") == "lo-1" and o.find_module("calc") is None and o.find_module("start") == "lo-1", "the Start Center is any LibreOffice window"
    for bad in ("math", "", None):
        assert o.new(bad, "chat")["ok"] is False, bad
    # the Start Center itself: soffice.exe alone, its window titled just "LibreOffice"
    o.launcher_new = lambda module: starts.append(module) or d.windows.__setitem__("0x4d", "LibreOffice") or True
    r = o.new("start", "chat")
    assert r == {"ok": True, "key": "lo-3", "name": "LibreOffice"} and starts[-1] == "start", r
    assert [c for c in d.calls if c["cmd"] == "find"][-1] == {"cmd": "find", "prefix": "", "suffix": "LibreOffice"}
    assert o.view()[-1]["module"] == "start"
    # the real launcher: soffice.exe with the module's switch, nothing else on the line
    argv = []
    import subprocess
    orig = subprocess.Popen
    subprocess.Popen = lambda a, **kw: argv.append(a) or type("P", (), {})()
    try:
        assert office._launch_new("calc") is True and office._launch_new("start") is True
    finally:
        subprocess.Popen = orig
    assert argv == [[office.SOFFICE, "--calc"], [office.SOFFICE]], argv


def test_a_new_document_saved_under_a_name_keeps_its_button_and_takes_the_name(tmp_path):
    o, d, _ = _office(tmp_path)
    o.launcher_new = lambda module: d.windows.__setitem__("0x3c", "Untitled 1 - LibreOffice Calc") or True
    o.new("calc", "chat")
    d.windows["0x3c"] = "Budget 2027.ods - LibreOffice Calc"   # he saved it: the same window, another title
    o.refresh(force=True)
    assert o.view() == [{"key": "lo-1", "name": "Budget 2027.ods", "ready": True, "module": "calc", "place": "chat"}]
    assert not any(c["cmd"] == "release" for c in d.calls)
    d.windows["0x3c"] = "LibreOffice"   # he closed the document: the Start Center is left — let go, as before
    o.refresh(force=True)
    assert o.view() == [] and {"cmd": "release", "hwnd": "0x3c"} in d.calls
    assert office.module_of("Untitled 1 - LibreOffice Writer") == "writer" and office.module_of("LibreOffice") == "start"
    assert office.module_of("x - LibreOffice Impress") == "impress" and office.module_of("Notepad") is None and office.module_of(None) is None


def test_a_document_a_session_opens_docks_in_its_place_and_place_of_says_where_its_button_is(tmp_path):
    """CFG-1474 follow-up (Q-1474-TAB "The opening session's tab"): a document open-file.sh hands over docks in the chat widget of
    the session that opened it; place_of names a docked document's place without asking Windows (the server answers open-file.sh
    with it). The same document again stays where its button is."""
    o, d, launched = _office(tmp_path)
    d.windows["0x1a"] = "Angebot Müller.docx - LibreOffice Writer"
    assert o.open(DOCX, "chatw-2") == {"ok": True, "key": "lo-1"}
    calls = len(d.calls)
    assert o.place_of("lo-1") == "chatw-2" and len(d.calls) == calls, "no helper call: the place is AFOS's own record"
    assert o.view()[0]["place"] == "chatw-2"
    assert o.open(DOCX, "chat") == {"ok": True, "key": "lo-1"} and o.place_of("lo-1") == "chatw-2" and launched == [DOCX]
    for bad in ("lo-9", "", None, 5):
        assert o.place_of(bad) is None, bad


def test_a_document_whose_chat_widget_closed_before_the_page_took_it_moves_to_the_chat(tmp_path):
    """CFG-1474 follow-up: the widget chosen for a session's document closed before the page took the open — the page shows it in
    the primary chat widget (Q-1474-TAB's fallback), and its button must be there too: set_place moves AFOS's record."""
    o, d, _ = _office(tmp_path)
    d.windows["0x1a"] = "Angebot Müller.docx - LibreOffice Writer"
    o.open(DOCX, "chatw-2")
    calls = len(d.calls)
    assert o.set_place("lo-1", "chat") is True and o.place_of("lo-1") == "chat" and len(d.calls) == calls
    assert o.view()[0]["place"] == "chat"
    for key, place in (("lo-9", "chat"), (None, "chat"), ("lo-1", ""), ("lo-1", None), ("lo-1", 5)):
        assert o.set_place(key, place) is False, (key, place)
    assert o.place_of("lo-1") == "chat"


def test_a_chat_widget_may_show_a_docked_document_as_its_tab():
    """CFG-1469: a document opened from a chat widget's "+" is that widget's active tab (`office:<key>`, like the browser's web:dock:
    never one of its hand tabs); anything else that is not a tab of its own is not kept as active."""
    from aos import chatwidgets
    learned = {"__chatw__": {"chatw-1": {"tabs": ["alpha"], "active": "office:lo-3"}, "chatw-2": {"tabs": ["beta"], "active": "office:"},
                             "chatw-3": {"tabs": [], "active": "office:lo-1"}}}
    w = chatwidgets.of(learned)
    assert w["chatw-1"] == {"tabs": ["alpha"], "active": "office:lo-3"}
    assert w["chatw-2"] == {"tabs": ["beta"], "active": "beta"}, "not a document key: the first tab"
    assert w["chatw-3"] == {"tabs": [], "active": "office:lo-1"}, "a widget with nothing but its document"
    assert chatwidgets.set_tabs(learned, "chatw-1", ["alpha", "office:lo-3"], "office:lo-3")["__chatw__"]["chatw-1"]["tabs"] == ["alpha"], "a document is never a hand tab"
    # CFG-1507 C3: the embedded office's tab (office:<wopi id>) is kept as the active tab the same way, never as a hand tab
    e = chatwidgets.set_tabs(learned, "chatw-1", ["alpha", "office:a1b2c3d4e5f60718"], "office:a1b2c3d4e5f60718")["__chatw__"]["chatw-1"]
    assert e == {"tabs": ["alpha"], "active": "office:a1b2c3d4e5f60718"}, e
    assert chatwidgets.of({"__chatw__": {"chatw-1": {"tabs": ["alpha"], "active": "office:a b"}}})["chatw-1"]["active"] == "alpha", "not an id: the first tab"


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


# ---- the dock's server paths: retired for documents since CFG-1507 C3 (server.DESKTOP_DOCK off — /api/office open and new answer
# `retired`, /api/launch answers the embedded office's `office`; tests/test_office_code_server.py), switched on here for their own tests ----
def test_the_documents_widget_opens_office_files_in_libreoffice_only_where_there_is_a_driver(afos, monkeypatch):
    monkeypatch.setattr("server.DESKTOP_DOCK", True)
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
    # CFG-1715 S2: the answer names where it docked (no presentation widget on this desk: the chat, as before)
    assert _post(port, "/api/office", {"op": "open", "id": "doc:1"}) == (200, {"ok": True, "key": "lo-1", "place": "chat"})
    assert launched == [DOCX]
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/dock", timeout=10) as r:
        assert json.loads(r.read())["docs"] == [{"key": "lo-1", "name": "Angebot Müller.docx", "ready": True, "module": "writer", "place": "chat"}]
    assert _post(port, "/api/office", {"op": "show", "key": "lo-1", **GEO}) == (200, {"ok": True})


def test_the_plus_menus_office_document_opens_a_blank_one_docked_in_that_chat_widget(afos, tmp_path, monkeypatch):
    """CFG-1469: "+" › Office document › Writer | Calc | Impress | Draw — POST /api/office {op: new, kind, place}; a place that is no
    chat widget of this desktop is the chat; without the Windows helper nothing starts and the page is told why."""
    monkeypatch.setattr("server.DESKTOP_DOCK", True)
    port, app = afos
    r = _post(port, "/api/office", {"op": "new", "kind": "writer", "place": "chat"})
    assert r[0] == 200 and r[1]["ok"] is False and "LibreOffice" in r[1]["error"], r
    d = FakeDriver()
    starts = []
    app.office = office.Office(d, launcher=lambda p: True, owner_title=TITLE, spawn=lambda f: f(), sleep=lambda s: None)
    app.office.launcher_new = lambda module: starts.append(module) or d.windows.__setitem__("0x3c", "Untitled 1 - LibreOffice Calc") or True
    assert _post(port, "/api/office", {"op": "new", "kind": "calc", "place": "chatw-7"}) == (200, {"ok": True, "key": "lo-1", "name": "Untitled 1"})
    assert starts == ["calc"] and app.office.view()[0]["place"] == "chat", "chatw-7 is on no desktop here: the chat"
    assert _post(port, "/api/office", {"op": "new", "kind": "math"})[0] == 400


def test_the_page_moves_a_document_whose_chat_widget_is_gone_to_the_chat(afos, tmp_path):
    """CFG-1474 follow-up: POST /api/office {op: place, key, place} — the page showed a session's document in the primary chat
    widget because the widget chosen for it closed meanwhile; its button follows. A place that is no chat widget of this desktop
    is the chat; an unknown document is refused."""
    port, app = afos
    d = FakeDriver()
    d.windows["0x1a"] = "Angebot Müller.docx - LibreOffice Writer"
    app.office = office.Office(d, launcher=lambda p: True, owner_title=TITLE, spawn=lambda f: f(), sleep=lambda s: None)
    app.office.open(DOCX, "chatw-3")
    assert _post(port, "/api/office", {"op": "place", "key": "lo-1", "place": "chat"}) == (200, {"ok": True, "place": "chat"})
    assert app.office.place_of("lo-1") == "chat"
    app.office.set_place("lo-1", "chatw-3")
    assert _post(port, "/api/office", {"op": "place", "key": "lo-1", "place": "chatw-7"}) == (200, {"ok": True, "place": "chat"}), "no such widget: the chat"
    assert _post(port, "/api/office", {"op": "place", "key": "lo-9", "place": "chat"})[0] == 400


def test_a_taskbar_click_on_chrome_or_a_libreoffice_app_docks_it_in_the_chat_or_brings_its_docked_window_forward(afos, monkeypatch):
    """CFG-1469 (1–3): /api/launch for Chrome answers what to dock (Chrome's own startup pages, or its new-tab page) or names the
    docked window already there; for a LibreOffice app a new blank document docked in the chat, or the document of that app
    already docked; every other app starts as before."""
    monkeypatch.setattr("server.DESKTOP_DOCK", True)
    port, app = afos
    from aos import apps as A
    from test_apps import RAW
    ran = []
    app.apps = A.Apps(lister=lambda: A.parse(RAW), runner=lambda argv: ran.append(argv) or True)
    v = app.apps.view()
    chrome, writer, calc = v["pinned"][0]["id"], v["pinned"][1]["id"], v["start"][0]["id"]
    assert app.launch(chrome, "win:42") == {"ok": True, "dock": {"blank": True}}, "no docked window yet: open what Chrome's On startup opens (here: nothing set → a new tab)"
    assert ran == [], "Chrome itself is not started — the docked browser is"
    monkeypatch.setattr(app.apps, "startup", lambda: {"urls": ["https://a.example/", "https://b.example/"]})
    assert app.launch(chrome) == {"ok": True, "dock": {"urls": ["https://a.example/", "https://b.example/"]}}
    monkeypatch.setattr(app.dock, "front_of", lambda place=None: (77, "chat"))
    assert app.launch(chrome, "win:42") == {"ok": True, "docked": {"kind": "web", "window": 77, "place": "chat"}}
    # LibreOffice: no helper here → the app starts as before (the shortcut)
    assert app.launch(writer)["ok"] is True and ran[-1][-4:-2] == ["-Path", "C:\\P\\Writer.lnk"]
    d = FakeDriver()
    starts = []
    app.office = office.Office(d, launcher=lambda p: True, owner_title=TITLE, spawn=lambda f: f(), sleep=lambda s: None)
    app.office.launcher_new = lambda module: starts.append(module) or d.windows.__setitem__(f"0x{len(starts)}c", f"Untitled 1 - LibreOffice {module.title()}") or True
    assert app.launch(writer) == {"ok": True, "dock": {"office": "lo-1", "name": "Untitled 1", "place": "chat"}} and starts == ["writer"]
    assert app.launch(writer) == {"ok": True, "docked": {"kind": "office", "key": "lo-1", "place": "chat"}}, "Writer is docked already: its button, no second start"
    assert app.launch(calc) == {"ok": True, "dock": {"office": "lo-2", "name": "Untitled 1", "place": "chat"}} and starts == ["writer", "calc"]
    assert len(ran) == 1, "no shortcut was started for a LibreOffice app once the helper is there"
    # any other app: as before (the shortcut, or the running window's pid)
    assert app.launch("win:42") == {"ok": True} or app.launch("win:42")["ok"] is True
    assert app.launch("app:000000000000") == {"ok": False}


# ---- CFG-1729 (the user 2026-12-23: "applications started through the bottom afos taskbar ... dont come to forground at or after
# launch"): a docked document's window takes the foreground the first time it is shown after it was adopted — and again after a
# taskbar click on its app brought it forward — never on the placements that follow ----
def test_a_new_docked_window_takes_the_foreground_once_at_its_first_placement(tmp_path):
    o, d, _ = _office(tmp_path)
    o.launcher_new = lambda module: d.windows.__setitem__("0x3c", "Untitled 1 - LibreOffice Writer") or True
    key = o.new("writer", "chat")["key"]
    assert not [c for c in d.calls if c["cmd"] == "front"], "not while it is hidden, before AFOS placed it"
    assert o.op({"op": "show", "key": key, **GEO}) == (200, {"ok": True})
    fronts = [c for c in d.calls if c["cmd"] == "front"]
    assert fronts == [{"cmd": "front", "hwnd": "0x3c"}]
    assert d.calls.index(fronts[0]) > max(i for i, c in enumerate(d.calls) if c["cmd"] == "setpos"), "after it was placed"
    o.op({"op": "show", "key": key, **GEO})
    assert len([c for c in d.calls if c["cmd"] == "front"]) == 1, "a placement that follows a move does not steal the focus"
    assert o.want_front(key) is True and o.want_front("lo-9") is False
    o.op({"op": "show", "key": key, **GEO})
    assert len([c for c in d.calls if c["cmd"] == "front"]) == 2


def test_a_taskbar_launch_drops_the_cached_taskbar_list_and_a_docked_app_comes_forward(afos, monkeypatch):
    """CFG-1729: the page reloads the taskbar right after a launch — the server's 15-s copy of the list goes, so the reload shows
    the app running; a click on a LibreOffice app whose document is docked arms its foreground for the page's next show."""
    monkeypatch.setattr("server.DESKTOP_DOCK", True)
    port, app = afos
    from aos import apps as A
    from test_apps import RAW
    app.apps = A.Apps(lister=lambda: A.parse(RAW), runner=lambda argv: True, front_script="C:\\f.ps1")
    v = app.apps.view()
    writer = v["pinned"][1]["id"]
    app._cache["apps"] = (9e12, {"cached": True})
    assert app.office.driver is None
    assert app.launch(writer) == {"ok": True} and "apps" not in app._cache, "a started app (no office helper: its shortcut): the next /api/apps asks the PC"
    app._cache["apps"] = (9e12, {"cached": True})
    assert app.launch("app:000000000000") == {"ok": False} and "apps" in app._cache, "nothing started: the copy stays"
    d = FakeDriver()
    app.office = office.Office(d, launcher=lambda p: True, owner_title=TITLE, spawn=lambda f: f(), sleep=lambda s: None)
    app.office.launcher_new = lambda module: d.windows.__setitem__("0x5e", "Untitled 1 - LibreOffice Writer") or True
    app._cache["apps"] = (9e12, {"cached": True})
    assert app.launch(writer)["dock"]["office"] == "lo-1" and "apps" not in app._cache
    app.office.op({"op": "show", "key": "lo-1", **GEO})
    n = len([c for c in d.calls if c["cmd"] == "front"])
    assert app.launch(writer)["docked"]["key"] == "lo-1"
    app.office.op({"op": "show", "key": "lo-1", **GEO})
    assert len([c for c in d.calls if c["cmd"] == "front"]) == n + 1, "the docked Writer comes to the foreground with its button"


def test_the_office_helper_has_a_front_command_that_takes_the_foreground_lock():
    """tools/office-dock.ps1's `front` (CFG-1729), read as text — it only runs on Windows."""
    src = open(os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(office.__file__))), "tools", "office-dock.ps1"), encoding="utf-8").read()
    assert '"front" { return [ordered]@{ ok = [AfosOffice]::Front((Hwnd $c.hwnd)) } }' in src
    for api in ("AttachThreadInput", "SetForegroundWindow", "GetForegroundWindow", "GetWindowThreadProcessId", "GetCurrentThreadId"):
        assert api in src, api
    assert "AttachThreadInput(me, fgt, false)" in src and "if (IsIconic(h)) ShowWindow(h, SW_RESTORE)" in src
