"""What a session opens for the user lands in AFOS (CFG-1474). The user, 2026-12-12: "aiware uses the browser to preview papers, and
i am sure many other projects and agents will open apps and browsers for stuff occasionally. these should always be opened within
AFOS tabs whenever possible, not as separate browser windows on top"; Q-1474-TAB: it lands in "The opening session's tab" — the
chat widget that shows the session that opened it; when that session's chat is open nowhere, the primary (first) chat widget.
open-file.sh posts the file or address to POST /api/opens; the page takes each open on its fleet-state poll and shows it where
the server said — a web page, PDF, image or HTML file as a docked website (the file served by AFOS itself under /open/<id>/…),
an office document as a tab of the embedded office (CFG-1507 C3, aos/officedocs.py; the desktop dock aos/office.py is retired for
documents, Q-1507-RETIRE). Nothing here opens anything on the user's PC: the office is a fake discovery, LibreOffice a spy that must
never be called, the browser is never asked."""
import json
import os
import threading
import time
import urllib.error
import urllib.request

import pytest

import server
from aos import office, officeproxy, opens
from aos.seeds import save_json
from aos.version import TITLE
from test_office import FakeDriver
from test_officedocs import FakeCode

PDF = b"%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n"


def _embedded(app, tmp_path):
    """The embedded office as the page sees it: a fake discovery (no CODE), the AFOS inbox as the root a session's copies land in
    (afos-remote.sh put) → that folder. The retired dock is a spy: a LibreOffice start is the failure."""
    app.code = app.officedocs.code = FakeCode()
    app.office = office.Office(FakeDriver(), launcher=lambda p: (_ for _ in ()).throw(AssertionError("desktop LibreOffice started: " + p)),
                               owner_title=TITLE, spawn=lambda f: None, sleep=lambda s: None)
    inbox = tmp_path / ".local" / "state" / "afos" / "inbox"
    inbox.mkdir(parents=True, exist_ok=True)
    return inbox


# ---- the pure half -----------------------------------------------------------------------------------------------------------
def test_kind_of_follows_open_file_shs_table_web_office_text_or_nothing():
    for n in ("report.pdf", "PHOTO.JPG", "a.png", "b.jpeg", "c.gif", "d.webp", "e.svg", "page.html", "page.htm"):
        assert opens.kind_of(n) == "web", n
    for n in ("Angebot.docx", "x.odt", "y.xlsx", "z.ods", "s.pptx", "t.odp", "old.doc", "old.xls", "old.ppt", "r.rtf"):
        assert opens.kind_of(n) == "office", n
    for n in ("notes.md", "log.txt", "run.log", "data.csv", "conf.yaml", "a.py", "b.sh", "c.json"):   # the Notepad row: a scratchpad (CFG-1214)
        assert opens.kind_of(n) == "text", n
    for n in ("Makefile", "archive.zip", "tool.exe", "x.bin", "", None):
        assert opens.kind_of(n) is None, repr(n)


def test_a_draw_file_is_an_office_document_like_writer_calc_and_impress_files():
    """CFG-1474 follow-up: "+" › Office document includes Draw (CFG-1469), so a Draw file a session opens docks like the others."""
    assert office.is_office("Skizze.odg") and office.is_office("PLAN.ODG")
    assert opens.kind_of("Skizze.odg") == "office"


def test_place_for_the_opening_sessions_tab_else_the_primary_chat_widget():
    main = {"tabs": ["alpha", "beta"], "active_tab": "beta"}
    none = {}
    # nowhere open, no project known, a plain shell: the primary chat widget
    assert opens.place_for("gamma", main, none, "cfg-agent-fleet") == "chat"
    assert opens.place_for(None, main, none, "cfg-agent-fleet") == "chat"
    assert opens.place_for("", {"tabs": [], "active_tab": None}, none, "cfg-agent-fleet") == "chat"
    # the main chat holds it: the main chat
    assert opens.place_for("alpha", main, none, "cfg-agent-fleet") == "chat"
    # a chat widget SHOWS it (its active tab) while the main chat only holds it: that widget
    cw = {"chatw-1": {"tabs": ["gamma", "alpha"], "active": "alpha"}}
    assert opens.place_for("alpha", main, cw, "cfg-agent-fleet") == "chatw-1"
    # the main chat shows it: the main chat, whatever a widget holds
    assert opens.place_for("beta", main, {"chatw-1": {"tabs": ["beta"], "active": "beta"}}, "cfg-agent-fleet") == "chat"
    # only a chat widget holds it, not as its active tab: that widget; two widgets: the one showing it, else the first
    assert opens.place_for("gamma", main, cw, "cfg-agent-fleet") == "chatw-1"
    two = {"chatw-1": {"tabs": ["gamma"], "active": "gamma"}, "chatw-2": {"tabs": ["gamma"], "active": "gamma"}}
    assert opens.place_for("gamma", main, two, "cfg-agent-fleet") == "chatw-1"
    two["chatw-1"]["active"] = None
    assert opens.place_for("gamma", main, two, "cfg-agent-fleet") == "chatw-2"
    # the Coordinator's tab (Home) is the main chat's own, never listed in its tabs; a widget showing it wins as for any session
    assert opens.place_for("cfg-agent-fleet", main, none, "cfg-agent-fleet") == "chat"
    assert opens.place_for("cfg-agent-fleet", main, {"chatw-3": {"tabs": ["cfg-agent-fleet"], "active": "cfg-agent-fleet"}}, "cfg-agent-fleet") == "chatw-3"
    # CFG-1720 (Q-HOME-DRAG: Home moves freely): Home moved into a chat widget is that widget's, shown or not
    held = {"chatw-2": {"tabs": ["alpha", "cfg-agent-fleet"], "active": "alpha"}}
    assert opens.place_for("cfg-agent-fleet", {"tabs": ["beta"], "active_tab": "beta"}, held, "cfg-agent-fleet") == "chatw-2"
    # another machine's session with the same project is another tab (project@machine): no match
    assert opens.place_for("beta", {"tabs": ["beta@z8"], "active_tab": "beta@z8"}, none, "cfg-agent-fleet") == "chat"


def _w(wid, place, url, desk="default", front=True, more=()):
    """A docked window as aos/dock.Dock.view() lists it: its tabs (the first the active one), its home."""
    tabs = [{"id": wid * 10, "url": url, "title": "", "active": True}] + [{"id": wid * 10 + i + 1, "url": u, "title": "", "active": False}
                                                                        for i, u in enumerate(more)]
    return {"id": wid, "tabs": tabs, "max": False, "home": {"desk": desk, "place": place}, "front": front}


def test_pane_for_a_browser_pane_showing_the_same_origin_takes_the_open_cfg_1563():
    """CFG-1563, the owner 2026-12-17: "your renders open in the left tab on top of the console, they should go to the middle
    widget" — an address whose origin a browser pane of the active desktop shows lands in THAT pane, its tab navigated there."""
    url = "http://127.0.0.1:8472/avatars.html"
    wins = [_w(1, "chat", url), _w(2, "pane-4", "http://127.0.0.1:8472/index.html"), _w(3, "chatw-1", url)]
    assert opens.pane_for(url, wins, ["pane-4"], "default") == {"place": "pane-4", "win": 2, "tab": 20}
    # an exact address beats an origin match, in another pane too; a pane's window behind its front one counts as well
    wins += [_w(5, "pane-6", "https://example.org/x"), _w(6, "pane-6", url, front=False)]
    assert opens.pane_for(url, wins, ["pane-4", "pane-6"], "default") == {"place": "pane-6", "win": 6, "tab": 60}
    # same origin = scheme, host and port: another port, another scheme, another host is no match
    for other in ("http://127.0.0.1:8473/avatars.html", "https://127.0.0.1:8472/avatars.html", "http://localhost:8472/avatars.html"):
        assert opens.pane_for(other, wins, ["pane-4", "pane-6"], "default") is None, other
    # only browser panes of the ACTIVE desktop, only a window's ACTIVE tab: the chat and chat widgets stay today's way
    assert opens.pane_for(url, [_w(1, "chat", url), _w(3, "chatw-1", url)], ["pane-4"], "default") is None
    assert opens.pane_for(url, [_w(2, "pane-4", url, desk="other")], ["pane-4"], "default") is None
    assert opens.pane_for(url, [_w(2, "pane-9", url)], ["pane-4"], "default") is None   # a pane that left the desk
    assert opens.pane_for(url, [_w(2, "pane-4", "https://a.example/", more=[url])], ["pane-4"], "default") is None
    # nothing to compare: no address, a window without tabs or home, his new-tab page ("")
    assert opens.pane_for("", wins, ["pane-4"], "default") is None and opens.pane_for(None, wins, ["pane-4"], "default") is None
    assert opens.pane_for(url, [{"id": 2, "tabs": []}, {"id": 3}, _w(4, "pane-4", "")], ["pane-4"], "default") is None
    assert opens.pane_for(url, None, None, "default") is None


def test_the_opens_store_keeps_a_bounded_number_of_records_and_takes_each_once():
    o = opens.Opens(clock=lambda: 1000.0, token=iter(f"id{i}" for i in range(100)).__next__)
    o.keep = 3
    a = o.add("web", "a.pdf", "chat", "beta", path="/tmp/a.pdf", words="show me")
    assert a["id"] == "id0" and a["href"] == "/open/id0/a.pdf" and a["ts"] == 1000 and a["words"] == "show me"
    assert [r["id"] for r in o.pending()] == ["id0"]
    assert o.take("id0") == a and o.pending() == [] and o.take("id0") is None and o.take("nope") is None
    assert o.file("id0") == ("/tmp/a.pdf", "application/pdf")   # served on after it was taken (a reload, the PDF viewer)
    o.add("web", "b b.html", "chat", None, path="/tmp/b b.html")
    c = o.add("office", "c.docx", "chat", None, key="lo-1", notice="Embedded office not running — c.docx was not opened")   # CFG-1507 C3: the page shows the line
    assert c["notice"] == "Embedded office not running — c.docx was not opened" and "notice" not in a
    o.add("web", "https://example.org/x", "chatw-1", None, url="https://example.org/x")
    assert o.file("id0") is None   # the oldest went: three are kept
    assert o.file("id1") == ("/tmp/b b.html", "text/html; charset=utf-8") and o.file("id2") is None and o.file("id3") is None
    assert [r["id"] for r in o.pending()] == ["id1", "id2", "id3"]
    assert o.pending()[0]["href"] == "/open/id1/b%20b.html" and o.pending()[2]["href"] == "https://example.org/x"


def test_served_files_outlive_a_restart_and_never_open_again_cfg_1689(tmp_path):
    """CFG-1689 (the user 2026-12-22 22:5x: PDFs do not show "properly" in AFOS): the served files lived in memory only, so after any AFOS
    restart (three releases that evening) a docked PDF tab — reloaded, re-requested by the PDF viewer, or reopened from its home by
    the dock — got {"error": "not found"}. The store keeps them in a 0600 file in the state dir; one written before the restart is
    served on, never pending again (a restart must not pop old opens up on his screen)."""
    p = tmp_path / "state" / "opens.json"
    o = opens.Opens(clock=lambda: 1000.0, token=iter(f"id{i}" for i in range(9)).__next__, path=str(p))
    o.keep = 2
    a = o.add("web", "a b.pdf", "pane-4", "beta", path="/tmp/a b.pdf")
    o.add("web", "b.html", "pane-4", None, path="/tmp/b.html")
    o.add("web", "https://example.org/x", "pane-4", None, url="https://example.org/x")   # an address: nothing to serve
    assert oct(p.stat().st_mode & 0o777) == "0o600"
    o2 = opens.Opens(path=str(p))
    assert o2.file("id1") == ("/tmp/b.html", "text/html; charset=utf-8"), "kept across the restart"
    assert o2.file(a["id"]) is None, "the bound holds in the file too"
    assert o2.pending() == [] and o2.take("id1") is None, "never pending again"
    o2.add("web", "c.pdf", "pane-4", None, path="/tmp/c.pdf")
    assert opens.Opens(path=str(p)).file("id1") == ("/tmp/b.html", "text/html; charset=utf-8")
    for junk in ("", "{", "[1, 2]", '{"items": [{"id": "../x", "path": "/etc/passwd"}, 7, {"id": "ok1", "path": 3}]}'):
        p.write_text(junk)
        j = opens.Opens(path=str(p))
        assert j.file("../x") is None and j.file("ok1") is None and j.pending() == [], junk


def test_a_docked_pdf_is_served_after_afos_restarts_cfg_1689(tmp_path):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    pdf = tmp_path / "FMT v36 changes highlighted.pdf"
    pdf.write_bytes(PDF)

    def start():
        cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                            model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(tmp_path / "nope.sh"))
        httpd = server.make_server(cfg)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        return httpd, httpd.server_address[1], httpd.RequestHandlerClass.app

    httpd, port, app = start()
    app.hands.connected = lambda: True
    _page_polls(port)
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(pdf), "project": "alpha"})
    assert st == 200 and r["ok"], r
    _post(port, "/api/opens", {"op": "take", "id": r["id"]})
    httpd.shutdown()
    httpd.server_close()
    httpd, port, app = start()
    try:
        st, h, raw = _get(port, r["href"])
        assert (st, h.get("Content-Type"), raw) == (200, "application/pdf", PDF), (st, raw[:80])
        assert _page_polls(port)["opens"] == [], "nothing pops up again after the restart"
    finally:
        httpd.shutdown()


def test_browser_pane_is_the_desktops_first_browser_widget_never_a_chat_widget_cfg_1689():
    """CFG-1689, the user 2026-12-22: "make sure you atempt to open pdfs and all review content in the central website/bhrowser
    widget" — the server names the first browser widget (by its number); the page, which sees their sizes, takes the largest."""
    assert opens.browser_pane(["pane-6", "pane-4", "chatw-1"]) == "pane-4"
    assert opens.browser_pane(["pane-10", "pane-9"]) == "pane-9", "by number, not by string order"
    for none in ([], ["chatw-1", "chatw-2"], None, ["chat", 7, "pane-x"]):
        assert opens.browser_pane(none) is None, none


def test_a_served_file_has_a_loopback_address_for_the_z8_browser_too_cfg_1689():
    """CFG-1689 B: the page builds a served file's address from its own origin — on the PC that is the forward to the Z8's AFOS
    (127.0.0.1:8433), which does not exist inside the Z8 browser (Chromium ON the Z8): the record also carries zhref, AFOS's own
    loopback address, which the Z8 browser reaches (its hands pairing speaks to the same 127.0.0.1:<port>)."""
    o = opens.Opens(clock=lambda: 1000.0, token=iter(f"id{i}" for i in range(9)).__next__, local=lambda: "http://127.0.0.1:8431")
    a = o.add("web", "report one.pdf", "pane-4", "beta", path="/tmp/report one.pdf")
    assert a["href"] == "/open/id0/report%20one.pdf" and a["zhref"] == "http://127.0.0.1:8431/open/id0/report%20one.pdf", a
    b = o.add("web", "example.org", "pane-4", "beta", url="https://example.org/x")
    assert "zhref" not in b, "an address is the same address in both browsers"
    assert o.pending()[0]["zhref"] == a["zhref"]
    assert "zhref" not in opens.Opens().add("web", "a.pdf", "chat", None, path="/tmp/a.pdf"), "no loopback known: none"


# ---- the server's door -------------------------------------------------------------------------------------------------------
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


def _get(port, path):
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}{path}", timeout=10) as r:
            return r.status, dict(r.headers), r.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read()


def _page_polls(port):   # a page is open: its fleet-state poll
    st, _, raw = _get(port, "/api/fleet-state")
    assert st == 200
    return json.loads(raw)


def test_a_file_lands_in_afos_only_while_a_page_is_open(afos, tmp_path):
    port, app = afos
    pdf = tmp_path / "report one.pdf"
    pdf.write_bytes(PDF)
    app.hands.connected = lambda: True   # a browser is paired: the page can dock a website
    assert _post(port, "/api/opens", {"op": "request", "path": str(pdf)}) == (200, {"ok": False, "error": opens.NO_PAGE})
    assert _page_polls(port)["opens"] == []
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(pdf), "project": "alpha", "words": "show me the paper"})
    assert (st, r["ok"], r["kind"], r["place"]) == (200, True, "web", "chat")
    oid = r["id"]
    assert r["href"] == f"/open/{oid}/report%20one.pdf"
    # pending for the page: on its fleet-state poll and on GET /api/opens
    fs = _page_polls(port)
    assert [(o["id"], o["kind"], o["name"], o["place"], o["project"], o["href"]) for o in fs["opens"]] == \
        [(oid, "web", "report one.pdf", "chat", "alpha", r["href"])]
    assert json.loads(_get(port, "/api/opens")[2])["opens"] == fs["opens"]
    # AFOS serves the file itself (the docked Chrome window gets an http address, never file://)
    st, h, raw = _get(port, r["href"])
    assert (st, h["Content-Type"], raw) == (200, "application/pdf", PDF)
    assert h.get("Content-Disposition", "").startswith("inline")
    # the page takes it once; a second page gets nothing; the file is served on
    st, t = _post(port, "/api/opens", {"op": "take", "id": oid})
    assert (st, t["ok"], t["open"]["id"], t["open"]["words"]) == (200, True, oid, "show me the paper")
    assert _page_polls(port)["opens"] == []
    assert _post(port, "/api/opens", {"op": "take", "id": oid})[1]["ok"] is False
    assert _get(port, r["href"])[0] == 200
    assert _get(port, "/open/nope/x.pdf")[0] == 404


def test_served_html_and_svg_run_in_a_sandbox_never_as_afos_itself(afos, tmp_path):
    port, app = afos
    app.hands.connected = lambda: True
    _page_polls(port)
    for name, ctype in (("page.html", "text/html; charset=utf-8"), ("pic.svg", "image/svg+xml"), ("pic.png", "image/png")):
        f = tmp_path / name
        f.write_bytes(b"<svg xmlns='http://www.w3.org/2000/svg'/>" if name.endswith("svg") else b"<html><script>1</script></html>")
        st, r = _post(port, "/api/opens", {"op": "request", "path": str(f)})
        assert (st, r["ok"], r["kind"]) == (200, True, "web"), r
        st, h, _ = _get(port, r["href"])
        assert (st, h["Content-Type"]) == (200, ctype)
        csp = h.get("Content-Security-Policy", "")
        if name.endswith("png"):
            assert "sandbox" not in csp   # an image needs none
        else:   # a script in a produced HTML report or SVG must not reach AFOS's own origin (its loopback API)
            assert csp.startswith("sandbox") and "allow-same-origin" not in csp, csp


def test_an_address_is_opened_as_it_is_and_bad_requests_are_refused(afos, tmp_path):
    port, app = afos
    app.hands.connected = lambda: True
    _page_polls(port)
    st, r = _post(port, "/api/opens", {"op": "request", "url": "https://example.org/paper?x=1", "project": "alpha"})
    assert (st, r["ok"], r["kind"], r["href"], r["name"]) == (200, True, "web", "https://example.org/paper?x=1", "example.org")
    assert _get(port, f"/open/{r['id']}/x")[0] == 404   # nothing of AFOS's to serve for an address
    for body, why in (({"op": "request", "url": "javascript:alert(1)"}, "address"),
                      ({"op": "request", "url": "file:///C:/x.pdf"}, "address"),
                      ({"op": "request", "path": "relative.pdf"}, "absolute"),
                      ({"op": "request", "path": str(tmp_path / "missing.pdf")}, "no such file"),
                      ({"op": "request", "path": str(tmp_path)}, "no such file"),
                      ({"op": "request"}, "path or url"),
                      ({"op": "dance"}, "unknown action"),
                      ({"op": "take"}, "taken already, or unknown")):
        st, r = _post(port, "/api/opens", body)
        assert r["ok"] is False and why in r["error"], (body, r)
        assert st == (200 if body.get("op") == "take" else 400), (body, st)


def test_what_afos_cannot_show_is_refused_so_open_file_sh_falls_back(afos, tmp_path):
    port, app = afos
    _page_polls(port)
    f = tmp_path / "archive.zip"   # a text file is a scratchpad since CFG-1214 (tests/test_scratchpad.py); what no app of ours shows is refused
    f.write_bytes(b"x")
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(f)})
    assert (st, r["ok"]) == (200, False) and "cannot show" in r["error"], r
    pdf = tmp_path / "a.pdf"
    pdf.write_bytes(PDF)
    assert app.hands.connected() is False
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(pdf)})   # no paired browser: no docked website possible
    assert (st, r["ok"]) == (200, False) and "browser" in r["error"], r
    # an office document with no embedded office configured (CFG-1507 C3, Q-1507-RETIRE): NOT refused — open-file.sh would start the
    # PC's LibreOffice — but accepted with the notice the page shows in the presentation widget; the retired dock is never asked
    docx = tmp_path / "Angebot.docx"
    docx.write_bytes(b"PK")
    assert app.office.driver is None and not app.code.configured()
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(docx), "win": "C:\\temp\\cc-open\\Angebot.docx"})
    assert (st, r["ok"], r["kind"], r["key"], r["place"]) == (200, True, "office", None, "chat") and officeproxy.UNCONFIGURED in r["notice"], r
    o = _page_polls(port)["opens"][-1]
    assert (o["kind"], o["key"], o["name"], o["notice"]) == ("office", None, "Angebot.docx", r["notice"])


def test_an_office_document_opens_in_the_embedded_office_as_a_tab_of_the_main_chat(afos, tmp_path):
    port, app = afos
    _page_polls(port)
    inbox = _embedded(app, tmp_path)
    docx = inbox / "Angebot.docx"
    docx.write_bytes(b"PK")
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(docx), "project": "beta"})   # no Windows path needed any more
    assert (st, r["ok"], r["kind"], r["place"]) == (200, True, "office", "chat") and "notice" not in r, r
    assert r["key"] == app.wopi.view()[0]["id"], "the embedded office's record"
    o = _page_polls(port)["opens"][0]
    assert (o["kind"], o["key"], o["name"], o["place"]) == ("office", r["key"], "Angebot.docx", "chat")
    assert [(d["name"], d["place"], d["project"]) for d in app.wopi.view()] == [("Angebot.docx", "chat", "beta")]
    assert app.office.view() == [], "the retired dock has nothing"
    # a document outside the roots (not a project checkout, not the inbox): a notice for the page, still nothing on the PC
    other = tmp_path / "Plan.odt"
    other.write_bytes(b"PK")
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(other), "win": "C:\\t\\Plan.odt", "project": "beta"})
    assert (st, r["ok"], r["key"]) == (200, True, None) and "outside" in r["notice"], r


def test_an_office_document_lands_in_the_chat_widget_showing_the_opening_session(afos, tmp_path):
    """Q-1474-TAB for documents too (no presentation widget on the desk — CFG-1741's rule, tests/test_present_opens.py): "The opening
    session's tab" — the chat widget that shows the session that opened it; the primary chat widget only when that session's chat
    is open nowhere. The same document again is the same record, where it is."""
    port, app = afos
    _page_polls(port)
    inbox = _embedded(app, tmp_path)
    app.desks.set_tabs(app.desks.active(), ["beta"], "beta")
    with app.lock:
        save_json(app._dp("learned.json"), dict(app.learned(), __chatw__={"chatw-1": {"tabs": ["alpha"], "active": "alpha"}}))
    files = {}
    for n in ("Angebot.docx", "Kalkulation.xlsx", "Plan.odt"):
        files[n] = inbox / n
        files[n].write_bytes(b"PK")
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(files["Angebot.docx"]), "project": "alpha"})
    assert (st, r["ok"], r["kind"], r["place"]) == (200, True, "office", "chatw-1"), r
    key = r["key"]
    assert [(d["name"], d["place"]) for d in app.wopi.view()] == [("Angebot.docx", "chatw-1")], "its tab in alpha's chat widget"
    assert [(o["key"], o["place"]) for o in _page_polls(port)["opens"]] == [(key, "chatw-1")]
    # the main chat shows beta: the main chat; a session open nowhere: the primary chat widget
    for n, project in (("Kalkulation.xlsx", "beta"), ("Plan.odt", "gamma")):
        st, r = _post(port, "/api/opens", {"op": "request", "path": str(files[n]), "project": project})
        assert (st, r["ok"], r["place"]) == (200, True, "chat"), (project, r)
    assert [(d["name"], d["place"]) for d in app.wopi.view()] == [("Angebot.docx", "chatw-1"), ("Kalkulation.xlsx", "chat"), ("Plan.odt", "chat")]
    # the same document again, from beta: the same record — it stays in alpha's widget, and the answer says so
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(files["Angebot.docx"]), "project": "beta"})
    assert (st, r["ok"], r["key"], r["place"]) == (200, True, key, "chatw-1"), r
    assert len(app.wopi.view()) == 3


def test_the_place_is_the_chat_widget_showing_the_opening_session(afos, tmp_path):
    port, app = afos
    app.hands.connected = lambda: True
    _page_polls(port)
    pdf = tmp_path / "a.pdf"
    pdf.write_bytes(PDF)
    app.desks.set_tabs(app.desks.active(), ["beta", "alpha"], "beta")
    with app.lock:
        save_json(app._dp("learned.json"), dict(app.learned(), __chatw__={"chatw-1": {"tabs": ["alpha", "gamma"], "active": "alpha"},
                                                                          "chatw-2": {"tabs": ["gamma"], "active": None}}))
    want = {"alpha": "chatw-1", "beta": "chat", "gamma": "chatw-2", "simopt": "chat", "": "chat", None: "chat"}
    for project, place in want.items():
        body = {"op": "request", "path": str(pdf), **({"project": project} if project is not None else {})}
        st, r = _post(port, "/api/opens", body)
        assert (st, r["ok"], r["place"]) == (200, True, place), (project, r)


def test_web_content_lands_in_the_desktops_browser_widget_office_stays_with_the_chat_cfg_1689(afos, tmp_path):
    """CFG-1689 (supersedes Q-1474-TAB for web content): a PDF, an HTML file, an image or an address a session opens goes to the
    active desktop's browser widget — the presentation surface of the Mixed desktop — whichever chat widget shows the session;
    an office document since CFG-1741 too (the presentation widget, aos/roles.py); no browser widget on the desk: today's place."""
    from aos import dock
    port, app = afos
    app.hands.connected = lambda: True
    _page_polls(port)
    pdf = tmp_path / "UX-RATIONALE.pdf"
    pdf.write_bytes(PDF)
    app.desks.set_tabs(app.desks.active(), ["beta"], "beta")
    with app.lock:
        save_json(app._dp("learned.json"), dict(app.learned(), __chatw__={"chatw-1": {"tabs": ["alpha"], "active": "alpha"}},
                                                __panes__={"pane-6": {"tab": dock.TAB}, "pane-4": {"tab": dock.TAB}}))
    for body in ({"path": str(pdf)}, {"url": "https://example.org/paper"}):
        st, r = _post(port, "/api/opens", {"op": "request", "project": "alpha", **body})
        assert (st, r["ok"], r["kind"], r["place"]) == (200, True, "web", "pane-4"), (body, r)
    o = _page_polls(port)["opens"][0]
    assert o["href"].startswith("/open/") and o["zhref"] == f"http://127.0.0.1:{port}{o['href']}", o
    st, _, raw = _get(port, o["href"])
    assert (st, raw) == (200, PDF), "the loopback address serves the file as before"
    # an office document: since CFG-1741 (the owner 2026-12-24: "documents and programs should open in the centrt widget",
    # superseding Q-1474-TAB's session's chat widget for documents) the presentation widget — that browser widget, a chat widget
    # in its place now (tests/test_present_opens.py); in the embedded office (CFG-1507 C3)
    docx = _embedded(app, tmp_path) / "Angebot.docx"
    docx.write_bytes(b"PK")
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(docx), "project": "alpha"})
    assert (st, r["ok"], r["place"]) == (200, True, "chatw-2"), r
    # no browser widget on the desk and no presentation widget flagged: today's place (the chat widget showing the session)
    with app.lock:
        save_json(app._dp("learned.json"), {k: v for k, v in dict(app.learned(), __panes__={}).items() if k != "__presentation__"})
    st, r = _post(port, "/api/opens", {"op": "request", "project": "alpha", "path": str(pdf)})
    assert (st, r["ok"], r["place"]) == (200, True, "chatw-1"), r


def test_the_z8_browser_is_sent_the_loopback_address_of_a_served_file_cfg_1689(afos, tmp_path):
    """The viewer's open relays the loopback address unchanged to the Z8 browser's extension (no search, no rewrite)."""
    from aos import viewer
    from test_viewer import FakeHands
    port, app = afos
    h = FakeHands([{"ok": True, "created": True, "tab": 30}])
    app.viewer = viewer.Viewer(h)
    url = f"http://127.0.0.1:{port}/open/ab12/report%20one.pdf"
    st, r = _post(port, "/api/dock", {"browser": "z8", "op": "open", "text": url})
    assert (st, r["ok"], r.get("tab")) == (200, True, 30), r
    assert h.sent == [("z8", {"cmd": "dock.show", "open": url})], h.sent


def test_a_stale_page_counts_as_none(afos, tmp_path):
    port, app = afos
    app.hands.connected = lambda: True
    _page_polls(port)
    pdf = tmp_path / "a.pdf"
    pdf.write_bytes(PDF)
    app.page_at -= opens.PAGE_WINDOW + 1   # the last poll was long ago: the page is gone (closed without its beacon, the PC asleep)
    assert _post(port, "/api/opens", {"op": "request", "path": str(pdf)}) == (200, {"ok": False, "error": opens.NO_PAGE})
    _page_polls(port)
    assert _post(port, "/api/opens", {"op": "request", "path": str(pdf)})[1]["ok"] is True
    assert time.monotonic() - app.page_at < 5


def test_an_address_whose_origin_a_browser_pane_shows_lands_in_that_pane_reloaded_cfg_1563(afos):
    """CFG-1563 CLOSES ON: a session's 3D viewer covered its console in the chat widget while he already had a browser pane on
    that very page — now the open lands in that pane: its tab is navigated to the address (and so reloaded), no new window is
    docked, and the answer names the pane, so open-file.sh says where it landed. Another origin stays today's way."""
    from aos import dock
    from test_dock import GEO, FakeHands
    port, app = afos
    h = FakeHands([{"ok": True, "created": False, "tab": 41, "window": 4}, {"ok": True, "created": False, "tab": 51, "window": 5}])
    app.hands.connected = lambda: True   # a browser is paired; the dock speaks to the fake extension
    app.dock = dock.Dock(app.cfg.state_dir, h, spawn=lambda f: f(), places=app.dock_places)
    app.dock.settle_s = 0
    with app.lock:
        save_json(app._dp("learned.json"), dict(app.learned(), __panes__={"pane-4": {"tab": dock.TAB}}))
    app.desks.set_tabs(app.desks.active(), ["alpha"], "alpha")
    assert app.dock.open("http://127.0.0.1:8472/index.html", GEO, place="pane-4")["window"] == 4
    assert app.dock.open("https://example.org/", GEO, place="chat")["window"] == 5
    h.on_dock({"type": "event", "event": "dock.tabs", "current": 4, "windows": [
        {"id": 4, "tabs": [{"id": 41, "url": "http://127.0.0.1:8472/index.html", "title": "viewer", "active": True}]},
        {"id": 5, "tabs": [{"id": 51, "url": "https://example.org/", "title": "x", "active": True}]}]})
    _page_polls(port)
    n = len(h.sent)
    url = "http://127.0.0.1:8472/avatars.html"
    # CFG-1753 (Q-1753-BG): only an open he asked for (open-file.sh --ordered) may reload what the pane shows; one a session makes
    # on its own touches nothing there — no navigation, no window named; the page parks it as a background button in that place
    st, r = _post(port, "/api/opens", {"op": "request", "url": url, "project": "alpha", "words": ""})
    assert (st, r["ok"], r["kind"], r["place"]) == (200, True, "web", "pane-4"), r
    assert h.sent[n:] == [], "an open he did not ask for never navigates (reloads) the page the pane shows"
    o = _page_polls(port)["opens"][-1]
    assert "win" not in o and o["words"] == "", o
    st, r = _post(port, "/api/opens", {"op": "request", "url": url, "project": "alpha", "words": "open the avatars for me"})
    assert (st, r["ok"], r["kind"], r["place"]) == (200, True, "web", "pane-4"), r
    print("the open asked the extension:", h.sent[n:])
    assert h.sent[n:] == [{"cmd": "dock.go", "tab": 41, "url": url}], "the pane's own tab navigated, no new docked window"
    o = _page_polls(port)["opens"][-1]
    assert (o["place"], o["win"], o["href"]) == ("pane-4", 4, url), "the page brings that pane's window forward, docks nothing"
    # the same address again: the pane shows it now (exact match), reloaded again
    h.on_dock({"type": "event", "event": "dock.tabs", "current": 4, "windows": [
        {"id": 4, "tabs": [{"id": 41, "url": url, "title": "viewer", "active": True}]},
        {"id": 5, "tabs": [{"id": 51, "url": "https://example.org/", "title": "x", "active": True}]}]})
    m = len(h.sent)
    assert _post(port, "/api/opens", {"op": "request", "url": url, "project": "alpha", "words": "show it again"})[1]["place"] == "pane-4"
    assert h.sent[m:] == [{"cmd": "dock.go", "tab": 41, "url": url}]
    m = len(h.sent)
    assert _post(port, "/api/opens", {"op": "request", "url": url, "project": "alpha"})[1]["place"] == "pane-4"
    assert h.sent[m:] == [], "unordered: the page he is looking at is not reloaded"
    # an origin only the chat shows, or none: nothing relayed, no window named — CFG-1689 (superseding Q-1474-TAB for web content):
    # a new website in the desktop's browser widget, no longer the opening session's chat place
    k = len(h.sent)
    for other in ("https://example.org/paper", "https://elsewhere.example/"):
        st, r = _post(port, "/api/opens", {"op": "request", "url": other, "project": "alpha"})
        assert (st, r["ok"], r["place"]) == (200, True, "pane-4"), (other, r)
        assert "win" not in _page_polls(port)["opens"][-1]
    assert h.sent[k:] == []


def test_a_pane_open_the_browser_refuses_falls_back_to_todays_place_cfg_1563(afos):
    """The extension refuses the navigation (the tab went meanwhile): the open docks as a new website — CFG-1689: in the desktop's
    browser widget (it was the session's chat place under Q-1474-TAB)."""
    from aos import dock
    from test_dock import GEO, FakeHands
    port, app = afos
    h = FakeHands([{"ok": True, "created": False, "tab": 41, "window": 4}, {"ok": False, "error": "not a tab of the docked window"}])
    app.hands.connected = lambda: True
    app.dock = dock.Dock(app.cfg.state_dir, h, spawn=lambda f: f(), places=app.dock_places)
    with app.lock:
        save_json(app._dp("learned.json"), dict(app.learned(), __panes__={"pane-4": {"tab": dock.TAB}}))
    app.dock.open("http://127.0.0.1:8472/index.html", GEO, place="pane-4")
    h.on_dock({"type": "event", "event": "dock.tabs", "current": 4, "windows": [
        {"id": 4, "tabs": [{"id": 41, "url": "http://127.0.0.1:8472/index.html", "title": "viewer", "active": True}]}]})
    _page_polls(port)
    st, r = _post(port, "/api/opens", {"op": "request", "url": "http://127.0.0.1:8472/avatars.html", "project": "alpha", "words": "open it"})
    assert (st, r["ok"], r["place"]) == (200, True, "pane-4"), r
    assert "win" not in _page_polls(port)["opens"][-1]
    assert [m["cmd"] for m in h.sent].count("dock.go") == 1, "his order asked the pane to navigate; it refused"
