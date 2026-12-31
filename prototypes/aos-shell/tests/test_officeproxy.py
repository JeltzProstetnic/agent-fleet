"""aos/officeproxy.py (CFG-1507 C1, design §2 "Proxy /office/*"): Collabora Online's editor reaches the AFOS page through AFOS
itself, same origin, under /office/ — HTTP as a request-response relay, the editor's WebSocket (/office/cool/<doc>/ws) spliced
byte for byte. Here the upstream is a FAKE coolwsd (a stdlib server): the discovery XML, an editor page that echoes the headers
it got, a WebSocket echo, one POST route, and admin doors that must never be reached. Nothing of Collabora runs here."""
import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

import pytest

from aos import officeproxy, wsock

DISCOVERY = open(__file__.rsplit("/", 1)[0] + "/fixtures/wopi-discovery.xml", encoding="utf-8").read()


class FakeCode(BaseHTTPRequestHandler):
    """coolwsd under net.service_root=/office as AFOS reaches it: discovery, cool.html (echoes headers as JSON), a WebSocket echo,
    an insertfile POST (echoes the body's length), the admin doors (recorded: a proxied admin request is the failure)."""
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def _record(self):
        self.server.box["seen"].append({"method": self.command, "path": self.path, "headers": {k.lower(): v for k, v in self.headers.items()}})

    def _send(self, code, body, ctype="application/json", extra=()):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Set-Cookie", "cool_session=never-this; Path=/")
        for k, v in extra:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self._record()
        u = urlparse(self.path)
        if u.path == "/office/hosting/discovery":
            text = DISCOVERY.replace("http://127.0.0.1:9980/browser/abc1234/cool.html?", f"http://127.0.0.1:{self.server.server_address[1]}/office/browser/abc1234/cool.html?")
            return self._send(200, text.encode(), "text/xml")
        if u.path == "/office/browser/abc1234/cool.html":
            body = json.dumps({"headers": {k.lower(): v for k, v in self.headers.items()}, "query": u.query}).encode()
            return self._send(200, body, "text/html", extra=(("Content-Security-Policy", "frame-ancestors http://127.0.0.1:8431"), ("X-Upstream", "cool")))
        if u.path.startswith("/office/cool/") and u.path.endswith("/ws"):
            ws = wsock.accept(self)
            self.close_connection = True
            if ws is None:
                return
            try:
                ws.send_text("hello from cool " + (self.headers.get("Host") or ""))
                while True:
                    text = ws.recv_text()
                    ws.send_text("echo:" + text)
                    if text == "bye":
                        ws.close(1000, "bye")
                        return
            except wsock.Closed:
                return
        if u.path.startswith("/office/browser/dist/admin/") or u.path == "/office/cool/adminws":
            self.server.box["admin"] += 1
            return self._send(200, b"ADMIN")
        if u.path == "/office/slow":
            time.sleep(2)
            return self._send(200, b"late")
        self._send(404, b'{"error": "not found"}')

    def do_POST(self):
        self._record()
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n)
        if urlparse(self.path).path.startswith("/office/cool/") and self.path.endswith("/insertfile"):
            return self._send(200, json.dumps({"got": len(body), "ctype": self.headers.get("Content-Type")}).encode())
        self._send(404, b'{"error": "not found"}')


@pytest.fixture
def code():
    httpd = ThreadingHTTPServer(("127.0.0.1", 0), FakeCode)
    httpd.box = {"seen": [], "admin": 0}
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield httpd
    httpd.shutdown()


def _code(httpd, **kw):
    return officeproxy.Code(f"http://127.0.0.1:{httpd.server_address[1]}", **kw)


# ---- what may pass ------------------------------------------------------------------------------------------------------------
def test_only_plain_paths_under_office_pass_and_the_admin_doors_never():
    assert officeproxy.path_ok("/office/hosting/discovery") and officeproxy.path_ok("/office/browser/abc/cool.html")
    assert officeproxy.path_ok("/office/cool/http%3A%2F%2Fx/ws") and officeproxy.path_ok("/office/cool/abc/insertfile")
    for bad in ("/office", "/office/", "/offices/x", "/browser/x", "/office/../etc", "/office/a/./b", "/office//x", "/office/a\\b",
                "/office/cool/adminws", "/office/browser/dist/admin/admin.html", "/office/cool/getMetrics", "/office/cool/adminws/x",
                "/office/browser/abc1234/admin/admin.html", "/office/browser/abc1234/admin", "/office/browser/admin/x", "", None):   # review LOW: any admin segment under browser/
        assert not officeproxy.path_ok(bad), bad
    assert officeproxy.path_ok("/office/browser/abc1234/administration.js") and officeproxy.path_ok("/office/cool/admin-doc/ws"), "a segment that only contains the word is not the door"
    # the decoded path (the gate's string): CODE's WebSocket path decodes to a WOPISrc with "//" in it, which is fine; a climb or an
    # admin door behind %2e%2e or %61dmin is not
    assert officeproxy.decoded_ok("/office/cool/http://127.0.0.1:8431/wopi/files/abc/ws") and officeproxy.decoded_ok("/office/browser/x/cool.html")
    for bad in ("/office/browser/../cool/adminws", "/office/cool/adminws", "/office/browser/dist/admin/x", "/office/browser/abc1234/admin/x", "/browser/x", "", None):
        assert not officeproxy.decoded_ok(bad), bad


def test_url_of_takes_a_bare_origin_only():
    assert officeproxy.url_of("http://127.0.0.1:9980") == "http://127.0.0.1:9980" and officeproxy.url_of(" http://127.0.0.1:9980/ ") == "http://127.0.0.1:9980"
    assert officeproxy.url_of("http://127.0.0.1:9980/office") == "" and officeproxy.url_of("ftp://x") == "" and officeproxy.url_of("") == ""
    assert not officeproxy.Code("").configured() and officeproxy.Code("http://127.0.0.1:9").configured()


# ---- HTTP through the relay ------------------------------------------------------------------------------------------------------
def test_a_request_is_relayed_with_the_page_s_host_kept_cookies_dropped_and_forwarded_headers_added(code):
    c = _code(code)
    st, headers, body = c.request("GET", "/office/browser/abc1234/cool.html", "WOPISrc=x&lang=de",
                                  {"Host": "127.0.0.1:8431", "Cookie": "afos=secret", "Authorization": "Bearer nope", "Origin": "http://127.0.0.1:8431",
                                   "Accept": "text/html", "Connection": "keep-alive"}, None, client="127.0.0.1")
    assert st == 200
    seen = json.loads(body)
    assert seen["query"] == "WOPISrc=x&lang=de"
    h = seen["headers"]
    assert h["host"] == "127.0.0.1:8431", "the Host the page used, unchanged: CODE composes its WebSocket address from it (design §2)"
    assert "cookie" not in h and "authorization" not in h, "nothing of the page's identity travels upstream"
    assert h["accept"] == "text/html" and h["origin"] == "http://127.0.0.1:8431"
    assert h["x-forwarded-for"] == "127.0.0.1" and h["x-forwarded-proto"] == "http" and h["x-forwarded-host"] == "127.0.0.1:8431"
    hd = dict(headers)
    assert hd["Content-Type"] == "text/html" and hd["X-Upstream"] == "cool" and hd["Content-Security-Policy"].startswith("frame-ancestors")
    assert "Set-Cookie" not in hd and "Content-Length" not in hd and "Transfer-Encoding" not in hd and "Connection" not in hd


def test_a_post_body_passes_with_its_type_and_the_upstream_s_status_comes_back(code):
    c = _code(code)
    st, headers, body = c.request("POST", "/office/cool/abc/insertfile", "", {"Host": "127.0.0.1:8431", "Content-Type": "multipart/form-data; boundary=x"},
                                  b"x" * 1000, client="127.0.0.1")
    assert st == 200 and json.loads(body) == {"got": 1000, "ctype": "multipart/form-data; boundary=x"}
    st, _, _ = c.request("GET", "/office/nothing", "", {"Host": "127.0.0.1:8431"}, None, client="127.0.0.1")
    assert st == 404


def test_a_dead_upstream_is_unreachable_and_a_slow_one_times_out(code):
    dead = officeproxy.Code("http://127.0.0.1:9")
    with pytest.raises(officeproxy.Unreachable):
        dead.request("GET", "/office/hosting/discovery", "", {}, None)
    slow = _code(code, timeout=0.5)
    with pytest.raises(officeproxy.Unreachable):
        slow.request("GET", "/office/slow", "", {"Host": "x"}, None)


# ---- the WebSocket ---------------------------------------------------------------------------------------------------------------
def test_the_websocket_upgrade_is_relayed_and_bytes_pass_both_ways(code):
    import base64
    import os
    import socket
    c = _code(code)
    key = base64.b64encode(os.urandom(16)).decode()
    up, head, status, extra = c.ws_connect("/office/cool/abc/ws", "WOPISrc=x", {"Host": "127.0.0.1:8431", "Sec-WebSocket-Key": key, "Sec-WebSocket-Version": "13",
                                                                                 "Cookie": "afos=secret", "Origin": "http://127.0.0.1:8431", "Sec-WebSocket-Protocol": "chat"})
    assert status == 101 and head.startswith(b"HTTP/1.1 101") and b"Sec-WebSocket-Accept: " + wsock.accept_key(key).encode() in head
    seen = code.box["seen"][-1]
    assert seen["headers"]["host"] == "127.0.0.1:8431" and "cookie" not in seen["headers"] and seen["headers"]["sec-websocket-key"] == key
    assert seen["headers"]["sec-websocket-protocol"] == "chat" and seen["path"] == "/office/cool/abc/ws?WOPISrc=x"
    # the page's end: a socket pair spliced to the upstream — the bytes that came with the 101 (the upstream's first frame may ride
    # in the same segment) go to the page first, exactly as server._office_ws sends `head + extra`
    a, b = socket.socketpair()
    if extra:
        b.sendall(extra)
    t = threading.Thread(target=officeproxy.splice, args=(b, up), daemon=True)
    t.start()
    ws = wsock.WebSocket(a, a.makefile("rb"), mask=True)
    assert ws.recv_text().startswith("hello from cool 127.0.0.1:8431")
    ws.send_text("ping")
    assert ws.recv_text() == "echo:ping"
    ws.send_text("bye")
    assert ws.recv_text() == "echo:bye"
    t.join(timeout=5)
    assert not t.is_alive(), "the splice ends when the upstream closes"
    a.close()


def test_a_websocket_to_a_dead_upstream_is_unreachable():
    with pytest.raises(officeproxy.Unreachable):
        officeproxy.Code("http://127.0.0.1:9").ws_connect("/office/cool/abc/ws", "", {"Sec-WebSocket-Key": "a2V5a2V5a2V5a2V5a2V5a2U="})


# ---- discovery → the editor's address for the page -----------------------------------------------------------------------------
def test_discovery_is_fetched_once_and_the_editor_address_is_page_relative(code):
    c = _code(code)
    disc = c.discovery()
    assert disc and disc["ext"]["docx"].endswith("/office/browser/abc1234/cool.html?")
    assert c.discovery() is disc and sum(1 for s in code.box["seen"] if s["path"] == "/office/hosting/discovery") == 1, "cached"
    ed = c.editor("Angebot Müller.docx", "http://127.0.0.1:8431/wopi/files/abc")
    assert ed == "/office/browser/abc1234/cool.html?WOPISrc=http%3A%2F%2F127.0.0.1%3A8431%2Fwopi%2Ffiles%2Fabc", ed
    assert c.editor("paper.pdf", "http://127.0.0.1:8431/wopi/files/abc") is None, "no edit action: the page shows it another way"
    assert c.editor("tool.exe", "x") is None
    assert c.alive() is True


def test_an_unreachable_office_gives_no_discovery_and_says_so():
    c = officeproxy.Code("http://127.0.0.1:9")
    assert c.discovery() is None and c.editor("a.docx", "x") is None and c.alive() is False
    assert officeproxy.Code("").discovery() is None and officeproxy.Code("").alive() is False


def test_the_discovery_cache_expires(code):
    clock = [1000.0]
    c = _code(code, clock=lambda: clock[0])
    c.discovery()
    clock[0] += officeproxy.DISCOVERY_TTL + 1
    c.discovery()
    assert sum(1 for s in code.box["seen"] if s["path"] == "/office/hosting/discovery") == 2
