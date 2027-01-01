"""CFG-1715 S2 / CFG-1741 (the owner 2026-12-24, verbatim: "documents and programs should open in the centrt widget"): what a
session opens (a web page, a PDF, an office document, a text file) and what the taskbar starts docked (Chrome) lands in the
desktop's PRESENTATION widget (aos/roles.py) — the one he flagged in its ▾ menu, else today's guess, the first browser widget. A
document needs a chat widget: a browser widget that is the presentation widget becomes one in its very place first (as its "+"
does, CFG-1715 S1), keeping the flag. No presentation widget at all: today's places. Since CFG-1507 C3 (Q-1507-RETIRE) an office
document is the embedded office's tab (aos/officedocs.py), never the desktop dock's; the taskbar's Writer opens its new-document
dialog on the page."""
from test_office import FakeDriver
from test_opens import PDF, _embedded, _page_polls, _post, afos  # noqa: F401 — the same server door

from aos import chatwidgets, dock, office, panes, roles
from aos.seeds import save_json
from aos.version import TITLE


def _desk(app, **learned):
    with app.lock:
        save_json(app._dp("learned.json"), dict(app.learned(), **learned))


def _docx(app, tmp_path, name="Angebot.docx"):
    """A document the embedded office may open — in the AFOS inbox root (test_opens._embedded) — its path."""
    p = _embedded(app, tmp_path) / name
    p.write_bytes(b"PK")
    return str(p)


def test_web_content_lands_in_the_flagged_presentation_widget_a_chat_widget_too(afos, tmp_path):  # noqa: F811
    port, app = afos
    app.hands.connected = lambda: True
    _page_polls(port)
    pdf = tmp_path / "a.pdf"
    pdf.write_bytes(PDF)
    _desk(app, __chatw__={"chatw-1": {"tabs": ["alpha"], "active": "alpha"}, "chatw-2": {"tabs": [], "active": None}},
          __panes__={"pane-4": {"tab": dock.TAB}}, **{roles.KEY: "chatw-2"})
    st, r = _post(port, "/api/opens", {"op": "request", "project": "alpha", "path": str(pdf)})
    assert (st, r["ok"], r["place"]) == (200, True, "chatw-2"), r
    _desk(app, **{roles.KEY: "chat"})
    st, r = _post(port, "/api/opens", {"op": "request", "project": "alpha", "url": "https://example.org/x"})
    assert (st, r["ok"], r["place"]) == (200, True, "chat"), "the main chat flagged: there"


def test_an_office_document_opens_in_the_presentation_chat_widget_not_the_sessions(afos, tmp_path):  # noqa: F811
    port, app = afos
    _page_polls(port)
    docx = _docx(app, tmp_path)
    _desk(app, __chatw__={"chatw-1": {"tabs": ["alpha"], "active": "alpha"}, "chatw-2": {"tabs": [], "active": None}}, **{roles.KEY: "chatw-2"})
    st, r = _post(port, "/api/opens", {"op": "request", "path": docx, "project": "alpha"})
    assert (st, r["ok"], r["place"]) == (200, True, "chatw-2"), r
    assert [(d["name"], d["place"]) for d in app.wopi.view()] == [("Angebot.docx", "chatw-2")] and r["key"] == app.wopi.view()[0]["id"]


def test_a_document_for_a_browser_presentation_widget_makes_it_a_chat_widget_in_its_place(afos, tmp_path):  # noqa: F811
    port, app = afos
    _page_polls(port)
    docx = _docx(app, tmp_path)
    moved = []
    app.dock.rehome_place = lambda desk, pid, to: moved.append((pid, to)) or 0
    _desk(app, __chatw__={"chatw-1": {"tabs": ["alpha"], "active": "alpha"}}, __panes__={"pane-4": {"tab": dock.TAB}, "pane-6": {"tab": dock.TAB}},
          __side__={"pane-4": "center"})
    st, r = _post(port, "/api/opens", {"op": "request", "path": docx, "project": "alpha"})
    assert (st, r["ok"], r["place"]) == (200, True, "chatw-2"), "the guessed presentation widget (first browser widget) holds it now"
    learned = app.learned()
    assert list(panes.panes_with(learned, dock.TAB)) == ["pane-6"] and "chatw-2" in chatwidgets.of(learned)
    assert learned["__side__"]["chatw-2"] == "center" and moved == [("pane-4", "chatw-2")], "in its very place, its websites with it"
    assert roles.presentation(learned) == "chatw-2", "the widget that became a chat widget is still the presentation widget"


def test_the_website_it_shows_stays_a_tab_of_the_converted_widget_nothing_closed_or_reopened(afos, tmp_path):  # noqa: F811
    """Q-1715-DOCOPEN "Becomes a tab beside it" (the owner's AFK default): the browser presentation widget showing a website becomes
    a chat widget for a document — the website is still its tab, the same window (nothing sent to the browser), and the open names
    the widget it was (`was`) so the page renames the window's place instead of losing it."""
    from test_dock import GEO
    from test_dock_homes import A, _homed, _homes, _mirror
    port, app = afos
    _page_polls(port)
    docx = _docx(app, tmp_path)
    d, h, _, where = _homed(tmp_path / "dock", [{"ok": True, "created": True, "tab": 41, "window": 3}], panes=("pane-4",))
    d.open("https://a.example/", GEO, place="pane-4")
    _mirror(h, [{"id": 3, "tabs": [A]}], current=3)
    app.dock = d
    _desk(app, __panes__={"pane-4": {"tab": dock.TAB}})
    n = len(h.sent)
    st, r = _post(port, "/api/opens", {"op": "request", "path": docx, "project": "alpha", "words": "open it"})
    assert (st, r["ok"], r["place"]) == (200, True, "chatw-1"), r
    where["panes"] = ["chatw-1"]
    assert _homes(d) == {3: ("default", "chatw-1", True)}, "the website lives in the converted widget, still its front one"
    assert len(h.sent) == n, "nothing closed, moved or reopened in the browser"
    assert chatwidgets.of(app.learned())["chatw-1"]["active"] == "web:dock", "the website is the widget's tab until the page shows the document"
    o = _page_polls(port)["opens"][0]
    assert (o["place"], o["was"], o["key"]) == ("chatw-1", "pane-4", r["key"]), o


def test_a_document_that_does_not_open_never_converts_the_widget(afos, tmp_path):  # noqa: F811
    """A text file too large (or not UTF-8) for a scratchpad, a scratchpad already open, an office document already open, an office
    document the embedded office cannot take (no office configured; a path outside the roots): the browser presentation widget
    stays a browser widget."""
    from aos import scratchpad
    port, app = afos
    _page_polls(port)
    _desk(app, __panes__={"pane-4": {"tab": dock.TAB}})
    big = tmp_path / "big.txt"
    big.write_bytes(b"x" * (scratchpad.MAX_BYTES + 1))
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(big), "project": "alpha"})
    assert r["ok"] is False and panes.panes_with(app.learned(), dock.TAB) == ["pane-4"], r
    docx = tmp_path / "Angebot.docx"
    docx.write_bytes(b"PK")
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(docx), "win": "C:\\t\\Angebot.docx", "project": "alpha"})
    assert (r["ok"], r["key"]) == (True, None) and r["notice"] and panes.panes_with(app.learned(), dock.TAB) == ["pane-4"], "no office configured: a notice, nothing changed"
    note = tmp_path / "note.md"
    note.write_text("hello")
    pad = app.pads.open(str(note), "alpha", "", "chat")
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(note), "project": "alpha"})
    assert (r["ok"], r["place"], r["key"]) == (True, "chat", pad["id"]) and panes.panes_with(app.learned(), dock.TAB) == ["pane-4"], r
    inside = _docx(app, tmp_path)   # the office up now
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(docx), "project": "alpha"})
    assert (r["ok"], r["key"]) == (True, None) and "outside" in r["notice"] and panes.panes_with(app.learned(), dock.TAB) == ["pane-4"], "outside the roots: a notice, nothing changed"
    st, r = _post(port, "/api/office-doc", {"op": "open", "path": inside, "place": "chat"})
    assert st == 200
    st, r = _post(port, "/api/opens", {"op": "request", "path": inside, "project": "alpha"})
    assert (r["ok"], r["place"]) == (True, "chat") and panes.panes_with(app.learned(), dock.TAB) == ["pane-4"], "open already: it stays where its tab is"


def test_no_presentation_widget_keeps_todays_places(afos, tmp_path):  # noqa: F811
    port, app = afos
    _page_polls(port)
    docx = _docx(app, tmp_path)
    _desk(app, __chatw__={"chatw-1": {"tabs": ["alpha"], "active": "alpha"}})
    st, r = _post(port, "/api/opens", {"op": "request", "path": docx, "project": "alpha"})
    assert (st, r["ok"], r["place"]) == (200, True, "chatw-1"), "the opening session's chat widget, as Q-1474-TAB"


def test_the_taskbars_libreoffice_app_opens_the_embedded_offices_dialog_and_chrome_docks_in_the_presentation_widget(afos):  # noqa: F811
    port, app = afos
    from aos import apps as A
    from test_apps import RAW
    app.apps = A.Apps(lister=lambda: A.parse(RAW), runner=lambda argv: True)
    v = app.apps.view()
    chrome, writer = v["pinned"][0]["id"], v["pinned"][1]["id"]
    d = FakeDriver()
    started = []
    app.office = office.Office(d, launcher=lambda p: True, owner_title=TITLE, spawn=lambda f: f(), sleep=lambda s: None,
                               launcher_new=lambda module: started.append(module) or True)
    _desk(app, __chatw__={"chatw-1": {"tabs": [], "active": None}}, **{roles.KEY: "chatw-1"})
    # CFG-1507 C3 (Q-1507-RETIRE): no LibreOffice started, no widget converted yet — the page asks the document's name first and
    # /api/office-doc new picks the presentation widget when it creates the file
    assert app.launch(writer) == {"ok": True, "office": {"kind": "writer"}}
    assert started == [] and app.office.view() == [] and chatwidgets.of(app.learned())["chatw-1"]["tabs"] == []
    assert app.launch(chrome) == {"ok": True, "dock": {"blank": True, "place": "chatw-1"}}, "Chrome's startup pages, there"
    _desk(app, **{roles.KEY: None})
    assert app.launch(chrome) == {"ok": True, "dock": {"blank": True}}, "no presentation widget: the chat, as before"


def test_the_documents_widgets_office_file_opens_in_the_presentation_widget(afos, tmp_path):  # noqa: F811
    port, app = afos
    docx = _docx(app, tmp_path)
    app.recent.list = lambda: [{"id": "d1", "target": docx, "name": "Angebot.docx"}]
    _desk(app, __chatw__={"chatw-1": {"tabs": [], "active": None}}, **{roles.KEY: "chatw-1"})
    st, r = _post(port, "/api/office-doc", {"op": "open", "id": "d1"})
    assert (st, r["ok"], r["doc"]["place"]) == (200, True, "chatw-1"), r
    st, r = _post(port, "/api/office-doc", {"op": "open", "id": "d1", "place": "chatw-1"})
    assert r["doc"]["place"] == "chatw-1"
    # the retired desktop dock answers so and starts nothing (Q-1507-RETIRE)
    st, r = _post(port, "/api/office", {"op": "open", "id": "d1"})
    assert (st, r["ok"], r["retired"]) == (200, False, True)
