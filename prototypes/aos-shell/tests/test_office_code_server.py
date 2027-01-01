"""The embedded office through the AFOS server (CFG-1507 C1 + C4/C5 server half; design docs/design/cfg1507-collabora-in-afos.md §2;
review 2026-12-31 HIGH-1): POST /api/office-doc on :8431 opens a document (a Z8 path under the project checkouts, a PC path over the
hop, a new one by name and folder) and answers the page's record; Collabora Online's three WOPI calls go to AFOS's OWN WOPI listener
(server.make_wopi: /wopi/files/<id>[/contents] by the record's token and NOTHING else — the one door the container may reach); :8431
has no /wopi/ door; /office/* on :8431 relays the editor same-origin, HTTP and WebSocket, with the admin doors shut. The upstream is
test_officeproxy's FAKE coolwsd, the PC a fake hop; nothing of Collabora runs and no file of the user's is touched."""
import http.client
import json
import os
import threading
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer

import pytest

import server
from aos import apps as A
from aos import dock, machines, office, officedocs, officepc, officeproxy, panes, roles, winremote, wopi, wsock
from aos.seeds import save_json
from aos.version import TITLE
from test_apps import RAW
from test_office import FakeDriver
from test_officeproxy import FakeCode

REGISTRY = "## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n| cfg-agent-fleet | P0 | | ~/cfg-agent-fleet |\n"


@pytest.fixture
def code():
    httpd = ThreadingHTTPServer(("127.0.0.1", 0), FakeCode)
    httpd.box = {"seen": [], "admin": 0}
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield httpd
    httpd.shutdown()


def _afos(tmp_path, office_url, **extra):
    home = tmp_path / "home"
    fleet = home / "cfg-agent-fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "docs").mkdir()
    (fleet / "docs" / "Angebot Müller.docx").write_bytes(b"PK\x03\x04 angebot")
    (fleet / "registry.md").write_text(REGISTRY)
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (home / "elsewhere").mkdir()
    (home / "elsewhere" / "private.docx").write_bytes(b"PK\x03\x04 private")
    cfg = server.Config(fleet_root=str(fleet), home=str(home), state_dir=str(tmp_path / "state"), port=0, wopi_port=0, office_port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(tmp_path / "nope.sh"), office_url=office_url, **extra)
    httpd = server.make_server(cfg)
    wsrv = server.make_wopi(cfg, httpd)
    osrv = server.make_office(cfg, httpd)   # C3: the editor's own origin
    for s in (httpd, wsrv, osrv):
        threading.Thread(target=s.serve_forever, daemon=True).start()
    httpd.office_srv = osrv
    return httpd, wsrv, httpd.RequestHandlerClass.app, home


@pytest.fixture
def afos(tmp_path, code):
    httpd, wsrv, app, home = _afos(tmp_path, f"http://127.0.0.1:{code.server_address[1]}")
    yield {"port": httpd.server_address[1], "wopi": wsrv.server_address[1], "office": httpd.office_srv.server_address[1], "app": app, "home": home, "code": code}
    httpd.shutdown()
    wsrv.shutdown()
    httpd.office_srv.shutdown()


def _req(port, method, path, body=None, headers=None, raw=None):
    data = raw if raw is not None else (json.dumps(body).encode() if body is not None else None)
    hdr = {"Content-Type": "application/json"} if body is not None else {}
    hdr.update(headers or {})
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=data, headers=hdr, method=method)
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, dict(r.headers), r.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read()


def _json(port, method, path, body=None, headers=None):
    st, h, data = _req(port, method, path, body, headers)
    return st, json.loads(data)


ORIGIN = lambda port: f"http://127.0.0.1:{port}"  # noqa: E731


# ---- opening and the WOPI round trip ---------------------------------------------------------------------------------------------
def test_a_project_document_opens_and_collabora_s_three_calls_work_by_its_token_on_the_wopi_listener(afos):
    port, wp, home = afos["port"], afos["wopi"], afos["home"]
    path = str(home / "cfg-agent-fleet" / "docs" / "Angebot Müller.docx")
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "path": path, "project": "cfg-agent-fleet"}, {"Origin": ORIGIN(port)})
    assert st == 200 and body["ok"] is True, body
    doc = body["doc"]
    assert doc["name"] == "Angebot Müller.docx" and doc["project"] == "cfg-agent-fleet" and doc["place"] == "chat" and doc["write"] is True
    assert doc["wopisrc"] == f"http://127.0.0.1:{wp}/wopi/files/{doc['id']}" and doc["token"] and doc["ttl"] > 0, "the WOPISrc names the WOPI listener (HIGH-1)"
    assert doc["editor"].startswith("/office/browser/abc1234/cool.html?WOPISrc=http%3A%2F%2F127.0.0.1%3A"), doc["editor"]
    assert "path" not in doc and path not in json.dumps(body)
    tok = doc["token"]
    st, info = _json(wp, "GET", f"/wopi/files/{doc['id']}?access_token={tok}")
    assert st == 200 and info["BaseFileName"] == "Angebot Müller.docx" and info["Size"] == 12 and info["PostMessageOrigin"] == ORIGIN(port)
    assert info["UserCanWrite"] is True and info["SupportsLocks"] is False and info["DisableAISettings"] is True
    st, h, data = _req(wp, "GET", f"/wopi/files/{doc['id']}/contents", headers={"Authorization": f"Bearer {tok}"})
    assert (st, data) == (200, b"PK\x03\x04 angebot") and h["Content-Type"] == "application/octet-stream"
    st, h, data = _req(wp, "POST", f"/wopi/files/{doc['id']}/contents?access_token={tok}", raw=b"PK\x03\x04 saved",
                       headers={"X-COOL-WOPI-Timestamp": info["LastModifiedTime"], "Content-Type": "application/octet-stream"})
    assert st == 200 and json.loads(data)["LastModifiedTime"] and open(path, "rb").read() == b"PK\x03\x04 saved"
    versions = os.listdir(os.path.join(afos["app"].cfg.state_dir, "office", "versions", doc["id"]))
    assert len(versions) == 1
    # the view lists it without its token; GET /api/office-doc
    st, view = _json(port, "GET", "/api/office-doc")
    assert view["configured"] is True and view["alive"] is True and [d["name"] for d in view["docs"]] == ["Angebot Müller.docx"]
    assert "token" not in view["docs"][0] and view["pending"] == []
    assert _json(port, "POST", "/api/office-doc", {"op": "close", "id": doc["id"]})[0] == 200
    assert _json(wp, "GET", f"/wopi/files/{doc['id']}?access_token={tok}")[0] == 401


def test_the_wopi_listener_serves_nothing_but_the_three_calls_and_8431_has_no_wopi_door(afos):
    """Review HIGH-1: the container on host networking can open any loopback port; the nft rules leave it the WOPI port alone, and that
    port must be worth nothing beyond WOPI — no page, no /api, no relay, no static file."""
    port, wp, home = afos["port"], afos["wopi"], afos["home"]
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "path": str(home / "cfg-agent-fleet" / "docs" / "Angebot Müller.docx")})
    doc = body["doc"]
    for path in ("/", "/api/state", "/api/fleet-state", "/api/office-doc", "/api/opens", "/api/dock", "/office/browser/abc1234/cool.html",
                 "/office/hosting/discovery", "/app.js", "/index.html", "/api/hands", "/browser/api/health", "/wopi/", "/wopi/files"):
        st, h, data = _req(wp, "GET", path)
        assert st == 404, (path, st)
        assert b"<!doctype" not in data.lower() and b"<html" not in data.lower(), path
    for path, body in (("/api/office-doc", {"op": "open", "win": "C:\\Users\\M\\x.docx"}), ("/api/launch", {"id": "x"}), ("/api/chat", {"text": "hi"}),
                       ("/api/opens", {"op": "request", "path": "/x"}), ("/api/office", {"op": "new", "kind": "writer"}), ("/office/cool/abc/insertfile", {})):
        st, _, _ = _req(wp, "POST", path, body)
        assert st == 404, (path, st)
    ws = {"Upgrade": "websocket", "Connection": "Upgrade", "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ==", "Sec-WebSocket-Version": "13"}
    st, h, _ = _req(wp, "GET", "/office/cool/abc/ws", headers=ws)
    assert st == 404 and h.get("Upgrade") is None
    assert _json(wp, "GET", f"/wopi/files/{doc['id']}?access_token={doc['token']}")[0] == 200, "… while WOPI works there"
    # :8431 (the page's listener, which the container must never need) has no /wopi/ door at all
    assert _json(port, "GET", f"/wopi/files/{doc['id']}?access_token={doc['token']}")[0] == 404
    assert _json(port, "GET", f"/wopi/files/{doc['id']}/contents?access_token={doc['token']}")[0] == 404
    assert _json(port, "POST", f"/wopi/files/{doc['id']}/contents?access_token={doc['token']}", {"x": 1})[0] == 404
    assert open(str(home / "cfg-agent-fleet" / "docs" / "Angebot Müller.docx"), "rb").read() == b"PK\x03\x04 angebot"
    # the DNS-rebinding guard holds on the WOPI listener too: a Host that is not its own is refused
    st, _, _ = _req(wp, "GET", f"/wopi/files/{doc['id']}?access_token={doc['token']}", headers={"Host": f"127.0.0.1:{port}"})
    assert st == 403


def test_wopi_refuses_a_bad_token_an_oversized_or_chunked_put_before_reading(afos):
    port, wp, home = afos["port"], afos["wopi"], afos["home"]
    path = str(home / "cfg-agent-fleet" / "docs" / "Angebot Müller.docx")
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "path": path})
    doc = body["doc"]
    assert _json(wp, "GET", f"/wopi/files/{doc['id']}?access_token=wrong")[0] == 401
    assert _json(wp, "GET", f"/wopi/files/{doc['id']}")[0] == 401
    assert _json(wp, "GET", f"/wopi/files/nothere?access_token={doc['token']}")[0] == 401
    assert _json(wp, "GET", "/wopi/other")[0] == 404 and _json(wp, "GET", "/wopi/files/")[0] == 404
    st, _, _ = _req(wp, "POST", f"/wopi/files/{doc['id']}/contents?access_token={doc['token']}", raw=b"x",
                    headers={"Content-Type": "application/octet-stream", "Content-Length": str(wopi.MAX_BYTES + 1)})
    assert st == 413
    conn = http.client.HTTPConnection("127.0.0.1", wp, timeout=10)
    conn.putrequest("POST", f"/wopi/files/{doc['id']}/contents?access_token={doc['token']}")
    conn.putheader("Transfer-Encoding", "chunked")
    conn.endheaders()
    conn.send(b"0\r\n\r\n")
    assert conn.getresponse().status == 411
    conn.close()
    assert open(path, "rb").read() == b"PK\x03\x04 angebot"


def test_only_documents_under_the_roots_open_and_the_rest_is_refused(afos):
    port, home = afos["port"], afos["home"]
    for path, st_expected in ((str(home / "elsewhere" / "private.docx"), 403), (str(home / "cfg-agent-fleet" / "docs" / "nope.docx"), 404),
                              (str(home / "cfg-agent-fleet" / "registry.md"), 400), ("docs/x.docx", 404)):
        st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "path": path})
        assert st == st_expected and body["ok"] is False, (path, st, body)
    assert _json(port, "GET", "/api/office-doc")[1]["docs"] == []
    assert _json(port, "POST", "/api/office-doc", {"op": "explode"})[0] == 400
    assert _json(port, "POST", "/api/office-doc", {"op": "open"})[0] == 400
    assert _json(port, "POST", "/api/office-doc", {"op": "open", "id": "doc:000000000000"})[0] == 404, "not in the recent or pinned list"
    assert _json(port, "POST", "/api/office-doc", {"op": "close", "id": "nope"})[0] == 404


def test_a_new_document_asks_for_its_name_then_lands_in_the_project_s_docs(afos):
    port, home = afos["port"], afos["home"]
    st, body = _json(port, "POST", "/api/office-doc", {"op": "new", "kind": "calc", "project": "cfg-agent-fleet"})
    assert st == 400 and body["need"] == ["name"] and body["folder"] == str(home / "cfg-agent-fleet" / "docs")
    st, body = _json(port, "POST", "/api/office-doc", {"op": "new", "kind": "calc", "project": "cfg-agent-fleet", "name": "Zahlen 2026"})
    assert st == 200 and body["doc"]["name"] == "Zahlen 2026.xlsx" and body["doc"]["editor"] and (home / "cfg-agent-fleet" / "docs" / "Zahlen 2026.xlsx").is_file()
    assert _json(port, "POST", "/api/office-doc", {"op": "new", "kind": "calc", "project": "cfg-agent-fleet", "name": "Zahlen 2026"})[0] == 409
    st, body = _json(port, "POST", "/api/office-doc", {"op": "new", "kind": "writer", "name": "x", "folder": str(home / "elsewhere")})
    assert st == 403 and not (home / "elsewhere" / "x.docx").exists()


def test_post_message_origin_is_the_configured_page_origin_never_an_opener_s_header(afos, tmp_path):
    """Review LOW-8: an opener's Origin header names nothing; the editor may post to the configured page origin, else :8431's own."""
    port, wp, home = afos["port"], afos["wopi"], afos["home"]
    path = str(home / "cfg-agent-fleet" / "docs" / "Angebot Müller.docx")
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "path": path}, {"Origin": "https://evil.example"})
    doc = body["doc"]
    assert _json(wp, "GET", f"/wopi/files/{doc['id']}?access_token={doc['token']}")[1]["PostMessageOrigin"] == ORIGIN(port)
    httpd, wsrv, app, home2 = _afos(tmp_path / "two", "http://127.0.0.1:9", office_page_origin="http://127.0.0.1:8433/")
    try:
        assert app.wopi.post_origin == "http://127.0.0.1:8433", "configured for the PC's forward on another port"
        h2, w2 = _afos(tmp_path / "three", "http://127.0.0.1:9", office_page_origin="javascript:x")[:2]
        try:
            assert h2.RequestHandlerClass.app.wopi.post_origin == f"http://127.0.0.1:{h2.server_address[1]}", "not an origin: the listener's own"
        finally:
            h2.shutdown()
            w2.shutdown()
    finally:
        httpd.shutdown()
        wsrv.shutdown()


# ---- the editor through the relay --------------------------------------------------------------------------------------------------
def test_the_editor_is_relayed_on_the_office_listener_with_its_host_and_no_cookie_and_the_admin_doors_are_shut(afos):
    port, code = afos["office"], afos["code"]
    st, h, data = _req(port, "GET", "/office/browser/abc1234/cool.html?WOPISrc=x", headers={"Cookie": "afos=secret", "Accept": "text/html"})
    assert st == 200 and h["X-Upstream"] == "cool" and h["Content-Type"] == "text/html"
    seen = json.loads(data)
    assert seen["headers"]["host"] == f"127.0.0.1:{port}" and "cookie" not in seen["headers"] and seen["headers"]["x-forwarded-for"] == "127.0.0.1"
    assert "Set-Cookie" not in h, "CODE's cookie never reaches the page"
    for bad in ("/office/cool/adminws", "/office/browser/dist/admin/admin.html", "/office/cool/getMetrics", "/office/%2e%2e/cool/adminws",
                "/office/browser/../cool/adminws", "/office/browser/abc1234/admin/admin.html", "/office/browser/abc1234/%61dmin/x"):
        st, _, _ = _req(port, "GET", bad)
        assert st == 404, bad
    assert code.box["admin"] == 0, "no admin request reached CODE"
    st, _, _ = _req(port, "GET", "/office/browser/abc1234/cool.html", headers={"Origin": "https://evil.example"})
    assert st == 403, "a foreign origin"
    st, _, _ = _req(port, "GET", "/office/browser/abc1234/cool.html", headers={"Sec-Fetch-Site": "cross-site"})
    assert st == 403
    st, _, data = _req(port, "POST", "/office/cool/abc/insertfile", raw=b"img" * 100, headers={"Content-Type": "multipart/form-data; boundary=x", "Origin": ORIGIN(port)})
    assert st == 200 and json.loads(data)["got"] == 300
    st, _, _ = _req(port, "POST", "/office/cool/abc/insertfile", raw=b"img", headers={"Content-Type": "multipart/form-data", "Origin": ORIGIN(port), "Content-Length": "99999999999"})
    assert st == 413


def test_the_editor_s_websocket_is_spliced_through_afos(afos):
    port = afos["office"]
    ws = wsock.connect("127.0.0.1", port, "/office/cool/http%3A%2F%2F127.0.0.1%3A8434%2Fwopi%2Ffiles%2Fabc/ws?WOPISrc=x", origin=ORIGIN(port))
    assert ws.recv_text() == f"hello from cool 127.0.0.1:{port}", "CODE saw the office listener's Host"
    ws.send_text("ping")
    assert ws.recv_text() == "echo:ping"
    ws.send_text("bye")
    assert ws.recv_text() == "echo:bye"
    seen = afos["code"].box["seen"][-1]
    assert seen["path"].startswith("/office/cool/http%3A%2F%2F127.0.0.1%3A8434%2Fwopi%2Ffiles%2Fabc/ws"), "relayed with the encoded WOPISrc segment as sent"
    with pytest.raises(wsock.HandshakeFailed):
        wsock.connect("127.0.0.1", port, "/office/cool/abc/ws", origin="https://evil.example")


def test_without_an_office_configured_the_relay_says_503_and_nothing_opens(tmp_path):
    httpd, wsrv, app, home = _afos(tmp_path, "")
    port, wp, op = httpd.server_address[1], wsrv.server_address[1], httpd.office_srv.server_address[1]
    try:
        st, body = _json(op, "GET", "/office/browser/x/cool.html")
        assert st == 503 and "AOS_OFFICE_URL" in body["error"]
        st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "path": str(home / "cfg-agent-fleet" / "docs" / "Angebot Müller.docx")})
        assert st == 503 and body["ok"] is False
        assert _json(port, "GET", "/api/office-doc")[1] == {"configured": False, "alive": False, "docs": [], "pending": []}
        assert _json(wp, "GET", "/wopi/files/x?access_token=y")[0] == 401, "the WOPI listener answers as always: no token, no file"
    finally:
        httpd.shutdown()
        wsrv.shutdown()
        httpd.office_srv.shutdown()


def test_a_dead_office_is_502_on_the_relay_and_503_for_an_open(tmp_path):
    httpd, wsrv, app, home = _afos(tmp_path, "http://127.0.0.1:9")
    port, op = httpd.server_address[1], httpd.office_srv.server_address[1]
    try:
        assert _json(op, "GET", "/office/browser/x/cool.html")[0] == 502
        assert _json(port, "POST", "/api/office-doc", {"op": "open", "path": str(home / "cfg-agent-fleet" / "docs" / "Angebot Müller.docx")})[0] == 503
    finally:
        httpd.shutdown()
        wsrv.shutdown()
        httpd.office_srv.shutdown()


# ---- CFG-1507 C3: the page's tab in the presentation widget; the desktop dock retired (Q-1507-RETIRE "Yes to both") ------------------
def _desk(app, **learned):
    with app.lock:
        save_json(app._dp("learned.json"), dict(app.learned(), **learned))


def _spy_office(app):
    """The retired desktop dock as a spy: any start of LibreOffice is the failure."""
    launched = []
    app.office = office.Office(FakeDriver(), launcher=lambda p: launched.append(("open", p)) or True, owner_title=TITLE,
                               launcher_new=lambda m: launched.append(("new", m)) or True, spawn=lambda f: None, sleep=lambda s: None)
    return launched


def _polls(port):   # a page is open: its fleet-state poll (the pending opens come with it)
    st, body = _json(port, "GET", "/api/fleet-state")
    assert st == 200
    return body


def test_a_document_lands_in_the_presentation_widget_a_browser_widget_becoming_a_chat_widget_in_its_place(afos):
    """CFG-1741 / CFG-1715 S2 (Q-1715-DOCOPEN "Becomes a tab beside it"): the page names no place — the document opens in the
    presentation widget; a browser widget that is it becomes a chat widget first (its websites stay its tabs: `was` tells the page
    to rename their place); a chat widget the page names wins; a refused open converts nothing; the same document again is its record."""
    port, home, app = afos["port"], afos["home"], afos["app"]
    docs = home / "cfg-agent-fleet" / "docs"
    (docs / "Zahlen.xlsx").write_bytes(b"PK\x03\x04 zahlen")
    (docs / "Plan.odt").write_bytes(b"PK\x03\x04 plan")
    moved = []
    app.dock.rehome_place = lambda desk, pid, to: moved.append((pid, to)) or 0
    _desk(app, __chatw__={"chatw-1": {"tabs": ["alpha"], "active": "alpha"}}, __panes__={"pane-4": {"tab": dock.TAB}}, __side__={"pane-4": "center"})
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "path": str(home / "elsewhere" / "private.docx")})
    assert st == 403 and panes.panes_with(app.learned(), dock.TAB) == ["pane-4"], "refused: the browser widget stays one"
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "path": str(docs / "Angebot Müller.docx"), "project": "cfg-agent-fleet"})
    assert st == 200 and body["doc"]["place"] == "chatw-2" and body["was"] == "pane-4" and moved == [("pane-4", "chatw-2")], body
    learned = app.learned()
    assert panes.panes_with(learned, dock.TAB) == [] and learned["__side__"]["chatw-2"] == "center" and roles.presentation(learned) == "chatw-2"
    st, again = _json(port, "POST", "/api/office-doc", {"op": "open", "path": str(docs / "Angebot Müller.docx")})
    assert again["doc"]["id"] == body["doc"]["id"] and again["doc"]["place"] == "chatw-2" and "was" not in again, "open already: the same record"
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "path": str(docs / "Zahlen.xlsx"), "place": "chatw-1"})
    assert st == 200 and body["doc"]["place"] == "chatw-1" and "was" not in body, "the page named a chat widget"
    _desk(app, **{roles.KEY: "chat"})
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "path": str(docs / "Plan.odt")})
    assert st == 200 and body["doc"]["place"] == "chat" and "was" not in body, "the main chat flagged: there"


def test_a_new_document_asks_for_its_name_before_any_widget_changes_then_lands_in_the_presentation_widget(afos):
    port, home, app = afos["port"], afos["home"], afos["app"]
    moved = []
    app.dock.rehome_place = lambda desk, pid, to: moved.append((pid, to)) or 0
    _desk(app, __panes__={"pane-4": {"tab": dock.TAB}})
    st, body = _json(port, "POST", "/api/office-doc", {"op": "new", "kind": "writer", "project": "cfg-agent-fleet"})
    assert st == 400 and body["need"] == ["name"] and body["folder"] == str(home / "cfg-agent-fleet" / "docs"), body
    assert panes.panes_with(app.learned(), dock.TAB) == ["pane-4"] and moved == [], "the name is asked for first: nothing converted"
    st, body = _json(port, "POST", "/api/office-doc", {"op": "new", "kind": "writer", "name": "Brief", "project": "cfg-agent-fleet"})
    assert st == 200 and body["doc"]["name"] == "Brief.docx" and body["doc"]["place"] == "chatw-1" and body["was"] == "pane-4", body
    assert (home / "cfg-agent-fleet" / "docs" / "Brief.docx").is_file() and body["folder"] == str(home / "cfg-agent-fleet" / "docs")
    st, body = _json(port, "POST", "/api/office-doc", {"op": "new", "kind": "writer", "name": "Brief", "project": "cfg-agent-fleet"})
    assert st == 409 and body["exists"] is True


def test_renew_and_place_serve_the_page_s_tab_after_a_reload_or_a_closed_widget(afos):
    port, home = afos["port"], afos["home"]
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "path": str(home / "cfg-agent-fleet" / "docs" / "Angebot Müller.docx")})
    doc = body["doc"]
    st, again = _json(port, "POST", "/api/office-doc", {"op": "renew", "id": doc["id"]})
    assert st == 200 and again["doc"]["id"] == doc["id"] and again["doc"]["token"] != doc["token"] and again["doc"]["editor"] == doc["editor"]
    assert _json(afos["wopi"], "GET", f"/wopi/files/{doc['id']}?access_token={again['doc']['token']}")[0] == 200
    assert _json(port, "POST", "/api/office-doc", {"op": "renew", "id": "nope"})[0] == 404
    _desk(afos["app"], __chatw__={"chatw-1": {"tabs": [], "active": None}})
    st, body = _json(port, "POST", "/api/office-doc", {"op": "place", "id": doc["id"], "place": "chatw-1"})
    assert (st, body) == (200, {"ok": True, "place": "chatw-1"}) and _json(port, "GET", "/api/office-doc")[1]["docs"][0]["place"] == "chatw-1"
    st, body = _json(port, "POST", "/api/office-doc", {"op": "place", "id": doc["id"], "place": "chatw-9"})
    assert body["place"] == "chat", "a widget not on the desk: the chat"


def test_a_sessions_office_document_opens_in_the_embedded_office_never_in_the_desktop_libreoffice(afos):
    """open-file.sh's ask (CFG-1474) for an office document: the embedded office's record, its tab in the presentation widget — a
    browser widget converted, its website kept (`was`) — the words carried (CFG-1753: shown in front only when he asked); the
    retired dock never starts LibreOffice."""
    port, home, app = afos["port"], afos["home"], afos["app"]
    launched = _spy_office(app)
    _polls(port)
    path = str(home / "cfg-agent-fleet" / "docs" / "Angebot Müller.docx")
    _desk(app, __chatw__={"chatw-1": {"tabs": ["alpha"], "active": "alpha"}}, __panes__={"pane-4": {"tab": dock.TAB}})
    st, r = _json(port, "POST", "/api/opens", {"op": "request", "path": path, "win": "C:\\t\\Angebot Müller.docx", "project": "alpha", "words": "open it for me"})
    assert (st, r["ok"], r["kind"], r["place"]) == (200, True, "office", "chatw-2") and "notice" not in r, r
    assert r["key"] == app.wopi.view()[0]["id"] and [v["name"] for v in app.wopi.view()] == ["Angebot Müller.docx"]
    o = _polls(port)["opens"][0]
    assert (o["kind"], o["key"], o["place"], o["was"], o["words"]) == ("office", r["key"], "chatw-2", "pane-4", "open it for me") and "notice" not in o
    st, r2 = _json(port, "POST", "/api/opens", {"op": "request", "path": path, "project": "beta"})
    assert (r2["ok"], r2["key"], r2["place"]) == (True, r["key"], "chatw-2"), "the same document from another session: its record, its place"
    assert _polls(port)["opens"][1]["words"] == "" and "was" not in _polls(port)["opens"][1], "a background tab, nothing converted again"
    # a document the office may not take (outside the roots): accepted with a notice for the page — open-file.sh must not start the
    # PC's LibreOffice for it (Q-1507-RETIRE); nothing is converted
    _desk(app, __panes__={"pane-6": {"tab": dock.TAB}}, **{roles.KEY: "pane-6"})
    st, r3 = _json(port, "POST", "/api/opens", {"op": "request", "path": str(home / "elsewhere" / "private.docx"), "project": "alpha", "words": "show it"})
    assert (st, r3["ok"], r3["kind"], r3["key"]) == (200, True, "office", None) and officedocs.OUTSIDE in r3["notice"], r3
    o3 = _polls(port)["opens"][-1]
    assert o3["key"] is None and o3["notice"] == r3["notice"] and o3["place"] == "chatw-1"
    assert panes.panes_with(app.learned(), dock.TAB) == ["pane-6"]
    assert launched == [] and app.office.view() == []


def test_with_the_office_not_running_an_office_open_is_a_notice_in_the_presentation_widget_not_the_desktop_libreoffice(tmp_path):
    httpd, wsrv, app, home = _afos(tmp_path, "")   # AOS_OFFICE_URL unset
    port = httpd.server_address[1]
    try:
        launched = _spy_office(app)
        _polls(port)
        _desk(app, __panes__={"pane-4": {"tab": dock.TAB}})
        path = str(home / "cfg-agent-fleet" / "docs" / "Angebot Müller.docx")
        st, r = _json(port, "POST", "/api/opens", {"op": "request", "path": path, "win": "C:\\t\\Angebot Müller.docx", "project": "alpha", "words": "open it"})
        assert (st, r["ok"], r["kind"], r["key"], r["place"]) == (200, True, "office", None, "chat") and officeproxy.UNCONFIGURED in r["notice"], r
        o = _polls(port)["opens"][0]
        assert o["key"] is None and o["notice"] == r["notice"] and o["name"] == "Angebot Müller.docx"
        assert panes.panes_with(app.learned(), dock.TAB) == ["pane-4"], "nothing converted for a notice"
        assert launched == [] and app.wopi.view() == []
        st, body = _json(port, "POST", "/api/office-doc", {"op": "new", "kind": "writer", "project": "cfg-agent-fleet"})
        assert st == 503 and officeproxy.UNCONFIGURED in body["error"], "the taskbar's Writer: the page shows the notice, asks no name"
    finally:
        httpd.shutdown()
        wsrv.shutdown()


def test_the_documents_widget_and_the_taskbar_route_to_the_embedded_office_and_the_desktop_dock_answers_retired(afos, monkeypatch):
    port, home, app = afos["port"], afos["home"], afos["app"]
    launched = _spy_office(app)
    path = str(home / "cfg-agent-fleet" / "docs" / "Angebot Müller.docx")
    monkeypatch.setattr(app.recent, "list", lambda: [{"id": "doc:000000000001", "target": path, "name": "Angebot Müller.docx", "kind": "document", "app": "Word", "when": ""},
                                                     {"id": "doc:000000000002", "target": "C:\\Users\\M\\x.docx", "name": "x.docx", "kind": "document", "app": "Word", "when": ""}])
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "id": "doc:000000000001"})
    assert st == 200 and body["doc"]["name"] == "Angebot Müller.docx", "a recent document that lives on this machine: by its path"
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "id": "doc:000000000002"})
    assert st == 400 and "PC" in body["error"], "a PC document needs the hop (none here)"
    assert _json(port, "POST", "/api/office-doc", {"op": "open", "id": "doc:nope"})[0] == 404
    # the desktop dock (CFG-1348/1469) is retired for documents: open and new answer so and start nothing (its code stays)
    for body in ({"op": "open", "id": "doc:000000000001"}, {"op": "new", "kind": "writer"}):
        st, r = _json(port, "POST", "/api/office", body)
        assert (st, r["ok"], r["retired"], r["error"]) == (200, False, True, office.RETIRED), r
    # the taskbar's Writer (CFG-1469 → C3): the page opens the new-document dialog; Chrome docks as before
    app.apps = A.Apps(lister=lambda: A.parse(RAW), runner=lambda argv: True)
    v = app.apps.view()
    chrome, writer = v["pinned"][0]["id"], v["pinned"][1]["id"]
    assert app.launch(writer) == {"ok": True, "office": {"kind": "writer"}}
    assert app.launch(chrome) == {"ok": True, "dock": {"blank": True}}
    assert launched == [] and app.office.view() == []


def test_the_state_carries_the_office_without_a_probe_and_a_chat_line_names_the_document(afos):
    port, home, app = afos["port"], afos["home"], afos["app"]
    path = str(home / "cfg-agent-fleet" / "docs" / "Angebot Müller.docx")
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "path": path, "project": "cfg-agent-fleet"})
    fid = body["doc"]["id"]
    seen = len(afos["code"].box["seen"])
    st, s = _json(port, "GET", "/api/state")
    assert st == 200 and s["office"]["configured"] is True and [d["id"] for d in s["office"]["docs"]] == [fid] and s["office"]["pending"] == []
    assert "alive" not in s["office"] and len(afos["code"].box["seen"]) == seen, "the state poll asked CODE nothing"
    assert "token" not in s["office"]["docs"][0] and path not in json.dumps(s["office"])
    assert app.with_page("summarize this", {"doc": fid}) == f"summarize this [AFOS: he is looking at the document Angebot Müller.docx in the embedded office ({path})]"


def test_the_editor_has_an_origin_of_its_own_the_office_listener_and_the_page_s_port_has_no_office_door(afos):
    """Review 2026-12-31, C3 design note ("sandbox without allow-same-origin, or on its own origin"): the editor is served from the
    office listener — the page's iframe loads it from there, so a compromised editor runs in http://127.0.0.1:<office>, a foreign
    origin to :8431's /api (CORS lets it read nothing, every origin check refuses it). The listener relays /office/ and nothing else;
    it takes the page's origin (the form post that loads the editor: Sec-Fetch-Site same-site) and its own (the editor's scripts,
    WebSocket, insertfile), a foreign page's never; :8431 has no /office/ door any more."""
    port, op, code = afos["port"], afos["office"], afos["code"]
    page, own = ORIGIN(port), ORIGIN(op)
    st, h, _ = _req(op, "POST", "/office/browser/abc1234/cool.html?WOPISrc=x", raw=b"access_token=t&access_token_ttl=1",
                    headers={"Content-Type": "application/x-www-form-urlencoded", "Origin": page, "Sec-Fetch-Site": "same-site", "Sec-Fetch-Dest": "iframe"})
    assert st == 404 or st == 200, "the page's form post reaches CODE (the fake answers GET only: 404 from it, never 403 from AFOS)"
    assert not (st == 403), "the page's origin loads the editor into the frame"
    for headers in ({"Origin": own, "Sec-Fetch-Site": "same-origin"}, {"Sec-Fetch-Site": "same-origin", "Sec-Fetch-Dest": "script"}, {}):
        st, h, _ = _req(op, "GET", "/office/browser/abc1234/cool.html", headers=headers)
        assert (st, h.get("X-Upstream")) == (200, "cool"), headers
    st, _, data = _req(op, "POST", "/office/cool/abc/insertfile", raw=b"img" * 3, headers={"Content-Type": "multipart/form-data", "Origin": own, "Sec-Fetch-Site": "same-origin"})
    assert st == 200 and json.loads(data)["got"] == 9, "the editor's own XHR"
    ws = wsock.connect("127.0.0.1", op, "/office/cool/abc/ws", origin=own)
    assert ws.recv_text().startswith("hello from cool")
    ws.send_text("bye")
    for headers in ({"Origin": "https://evil.example"}, {"Origin": "null"}, {"Origin": "null", "Sec-Fetch-Site": "cross-site"}, {"Origin": "http://localhost:9"}):
        assert _req(op, "GET", "/office/browser/abc1234/cool.html", headers=headers)[0] == 403, headers
        assert _req(op, "POST", "/office/cool/abc/insertfile", raw=b"x", headers={"Content-Type": "multipart/form-data", **headers})[0] == 403, headers
    assert _req(op, "POST", "/office/cool/abc/insertfile", raw=b"x", headers={"Content-Type": "multipart/form-data"})[0] == 403, "a POST without an Origin: not a browser's"
    with pytest.raises(wsock.HandshakeFailed):
        wsock.connect("127.0.0.1", op, "/office/cool/abc/ws", origin="https://evil.example")
    # the office listener serves nothing else: no page, no /api, no /wopi, no static file
    for path in ("/", "/index.html", "/app.js", "/api/state", "/api/office-doc", "/api/opens", "/wopi/files/x", "/browser/api/health"):
        st, _, data = _req(op, "GET", path)
        assert st == 404 and b"<html" not in data.lower(), path
    assert _req(op, "POST", "/api/office-doc", {"op": "close", "id": "x"}, headers={"Origin": own})[0] == 404
    # … and the page's port has no /office/ door: a frame there would share the page's origin
    assert _req(port, "GET", "/office/browser/abc1234/cool.html", headers={"Origin": page})[0] == 404
    assert _req(port, "GET", "/office/hosting/discovery")[0] == 404
    assert _req(port, "POST", "/office/cool/abc/insertfile", raw=b"x", headers={"Content-Type": "multipart/form-data", "Origin": page})[0] == 404
    assert code.box["admin"] == 0
    # the state tells the page where the editor lives
    st, s = _json(port, "GET", "/api/state")
    assert s["office"]["origin"] == own


def test_the_office_origin_the_page_reaches_is_configurable_for_the_pc_s_forward(tmp_path):
    httpd, wsrv, app, home = _afos(tmp_path, "http://127.0.0.1:9", office_origin="http://127.0.0.1:8445/")
    try:
        assert app.office_origin() == "http://127.0.0.1:8445", "a trailing slash is not a path"
        h2, w2, app2, _ = _afos(tmp_path / "two", "http://127.0.0.1:9", office_origin="javascript:x")
        try:
            assert app2.office_origin() == f"http://127.0.0.1:{app2.cfg.office_port}", "not an origin: the listener's own"
        finally:
            h2.shutdown()
            w2.shutdown()
            h2.office_srv.shutdown()
    finally:
        httpd.shutdown()
        wsrv.shutdown()
        httpd.office_srv.shutdown()


# ---- a PC document over the hop ------------------------------------------------------------------------------------------------------
@pytest.mark.owner
def test_a_pc_document_by_win_path_or_recent_id_is_fetched_and_written_straight_back(afos, monkeypatch):
    from test_officepc import WIN, PcDisk
    from test_winremote import CONFIG, Fake
    port, wp, app = afos["port"], afos["wopi"], afos["app"]
    disk = PcDisk()
    fake = Fake({"win.file": disk})
    link = winremote.PcLink(machines.Machines(CONFIG, runner=fake), "wsl")
    app.officedocs.pc = officepc.PcFiles(link, os.path.join(app.cfg.state_dir, "office"))
    monkeypatch.setattr(app.recent, "list", lambda: [{"id": "doc:0123456789ab", "target": WIN, "name": "Angebot.docx", "kind": "document", "app": "Word", "when": ""}])
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "id": "doc:0123456789ab"})
    assert st == 200 and body["doc"]["remote"] is True and body["doc"]["name"] == "Angebot.docx", body
    doc = body["doc"]
    st, info = _json(wp, "GET", f"/wopi/files/{doc['id']}?access_token={doc['token']}")
    assert info["Size"] == 13
    st, _, data = _req(wp, "POST", f"/wopi/files/{doc['id']}/contents?access_token={doc['token']}", raw=b"PK\x03\x04 from the editor",
                       headers={"X-COOL-WOPI-Timestamp": info["LastModifiedTime"], "Content-Type": "application/octet-stream"})
    assert st == 200 and disk.data == b"PK\x03\x04 from the editor", "the PC has the bytes"
    assert WIN not in json.dumps(_json(port, "GET", "/api/office-doc")[1]), "the view names no PC path"
    st, body = _json(port, "POST", "/api/office-doc", {"op": "open", "win": "C:\\Users\\M\\tool.exe"})
    assert st == 400
    assert _json(port, "POST", "/api/office-doc", {"op": "flush"})[1] == {"ok": True, "written": [], "conflicts": [], "waiting": []}
