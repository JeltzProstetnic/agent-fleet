"""The Z8 browser's stream through AFOS (CFG-1302 S3, design §2.2: "AFOS proxies neko's API and WebSocket under /browser/ (a stdlib
byte splice, behind the AFOS session). AFOS keeps neko's member credential in a 0600 file and adds it while proxying, so the page
never holds it."): aos/browserproxy.py against a FAKE upstream — a stdlib server that speaks neko's login (POST /api/login → a
session token, cookies off), its WebSocket (/api/ws?token=…, an echo) and one API route. Bytes pass both ways, a foreign Origin
gives 403, the upstream sees the token and never the page's cookies or origin, an unconfigured AFOS says 503, a dead upstream 502,
an expired token is renewed once. "No session gives 401" is the public listener's gate: tests/test_public_listener.py lists the
two routes. No neko runs here."""
import json
import os
import stat
import threading
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

import pytest

import server
from aos import browserproxy, wsock

CREDS = {"username": "afos", "password": "s3cret-neko-admin"}  # pragma: allowlist secret (a field name / fake test value)


class FakeNeko(BaseHTTPRequestHandler):
    """neko's doors as AFOS uses them: /api/login (JSON creds → {token}), /api/ws (token in the query, an echo that also speaks
    first), /api/health (Bearer). Every request's headers are recorded on the server (box)."""
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def _json(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Set-Cookie", "NEKO_SESSION=never-this; Path=/")   # what a cookie-enabled neko would add: must not reach the page
        self.end_headers()
        self.wfile.write(data)

    def _record(self):
        self.server.box["seen"].append({"path": self.path, "method": self.command, "headers": {k.lower(): v for k, v in self.headers.items()}})

    def do_POST(self):
        self._record()
        n = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(n) or b"{}")
        if self.path == "/api/login":
            self.server.box["logins"] += 1
            if body == CREDS:
                tok = f"tok-{self.server.box['logins']}"
                self.server.box["token"] = tok
                return self._json(200, {"id": "s1", "profile": {"name": "afos", "is_admin": True}, "state": {}, "token": tok})
            return self._json(401, {"message": "invalid credentials"})
        if self.path == "/api/room/control/request":
            if self.headers.get("Authorization") != f"Bearer {self.server.box['token']}":
                return self._json(401, {"message": "no authentication provided"})
            self.send_response(204)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self._json(404, {"message": "not found"})

    def do_GET(self):
        self._record()
        u = urlparse(self.path)
        bearer = self.headers.get("Authorization") == f"Bearer {self.server.box['token']}" and self.server.box["token"] is not None
        if u.path == "/api/health":
            if self.server.box.get("expire_once"):
                self.server.box["expire_once"] = False
                return self._json(401, {"message": "session expired"})
            if not bearer:
                return self._json(401, {"message": "no authentication provided"})
            return self._json(200, {"ok": True, "echo_cookie": self.headers.get("Cookie")})
        if u.path == "/api/ws":
            tok = parse_qs(u.query).get("token", [""])[0]
            if tok != self.server.box["token"] or self.server.box["token"] is None:
                return self._json(401, {"message": "no authentication provided"})
            ws = wsock.accept(self)
            self.close_connection = True
            if ws is None:
                return
            try:
                ws.send_json({"event": "system/init", "payload": {"session_id": "s1", "screen_size": {"width": 1920, "height": 1080, "rate": 30}}})
                while True:
                    text = ws.recv_text()
                    ws.send_text("echo:" + text)
                    if text == "bye":
                        ws.close(1000, "bye")
                        return
            except wsock.Closed:
                return
        self._json(404, {"message": "not found"})


@pytest.fixture
def neko():
    httpd = ThreadingHTTPServer(("127.0.0.1", 0), FakeNeko)
    httpd.box = {"seen": [], "logins": 0, "token": None, "expire_once": False}
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield httpd
    httpd.shutdown()


def _afos(tmp_path, **extra):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True, exist_ok=True)
    (fleet / "setup" / "config").mkdir(parents=True, exist_ok=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(tmp_path / "nope.sh"), **extra)
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd


def _creds(tmp_path, body=CREDS):
    tmp_path.mkdir(parents=True, exist_ok=True)
    p = tmp_path / "neko.json"
    p.write_text(json.dumps(body))
    p.chmod(0o600)
    return str(p)


@pytest.fixture
def afos(tmp_path, neko):
    httpd = _afos(tmp_path, neko_url=f"http://127.0.0.1:{neko.server_address[1]}", neko_creds=_creds(tmp_path))
    yield httpd.server_address[1], httpd.RequestHandlerClass.app, neko.box
    httpd.shutdown()


def _get(port, path, headers=None):
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", headers=headers or {})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, dict(r.headers), r.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read()


def _post(port, path, body=None, headers=None):
    data = json.dumps(body).encode() if body is not None else b""
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=data, headers={"Content-Type": "application/json", **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, dict(r.headers), r.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read()


# ---- the splice --------------------------------------------------------------------------------------------------------------

def test_the_websocket_splice_passes_bytes_both_ways_and_the_upstream_sees_the_token_and_nothing_of_the_page(afos):
    port, app, box = afos
    origin = f"http://127.0.0.1:{port}"
    ws = wsock.connect("127.0.0.1", port, "/browser/ws", origin=origin, host_header=f"127.0.0.1:{port}")
    first = json.loads(ws.recv_text())
    assert first["event"] == "system/init" and first["payload"]["screen_size"]["width"] == 1920, "the upstream speaks first: its bytes reach the page"
    ws.send_text("hi")
    assert ws.recv_text() == "echo:hi"
    ws.send_text(json.dumps({"event": "control/move", "payload": {"x": 10, "y": 20}}))
    assert json.loads(ws.recv_text()[5:]) == {"event": "control/move", "payload": {"x": 10, "y": 20}}
    big = "x" * 70000   # a frame over 64 KB (two length forms) passes whole
    ws.send_text(big)
    assert ws.recv_text() == "echo:" + big
    ws.send_text("bye")
    assert ws.recv_text() == "echo:bye"
    with pytest.raises(wsock.Closed) as e:
        ws.recv_text()
    assert e.value.code == 1000, "the upstream's close reaches the page as it was sent"
    up = [s for s in box["seen"] if s["path"].startswith("/api/ws")]
    assert len(up) == 1 and parse_qs(urlparse(up[0]["path"]).query) == {"token": ["tok-1"]}, up
    h = up[0]["headers"]
    assert "cookie" not in h and "origin" not in h and h.get("upgrade") == "websocket", "the page's cookies and origin never travel upstream"
    assert box["logins"] == 1 and [s["path"] for s in box["seen"]][0] == "/api/login", "one login, before the first upstream call"
    assert "tok-1" not in json.dumps(app.dock_view()), "the member token stays on the server"


def test_a_foreign_or_missing_origin_is_refused_before_anything_reaches_the_upstream(afos):
    port, app, box = afos
    for origin in ("https://evil.example", "null", f"http://127.0.0.1:{port + 1}", None):
        with pytest.raises(wsock.HandshakeFailed) as e:
            wsock.connect("127.0.0.1", port, "/browser/ws", origin=origin, host_header=f"127.0.0.1:{port}")
        assert e.value.status == 403, origin
    assert box["seen"] == [] and box["logins"] == 0
    st, h, data = _get(port, "/browser/ws")   # a plain GET without the upgrade headers: 400, no upstream call
    assert st == 400 and box["seen"] == []


def test_the_api_proxy_adds_the_bearer_strips_cookies_and_renews_an_expired_token_once(afos):
    port, app, box = afos
    st, h, data = _get(port, "/browser/api/health", headers={"Cookie": "__Host-afos=page-session; other=1"})
    assert st == 200 and json.loads(data) == {"ok": True, "echo_cookie": None}, data
    assert "Set-Cookie" not in h and h.get("Content-Type", "").startswith("application/json")
    up = [s for s in box["seen"] if s["path"] == "/api/health"]
    assert up[-1]["headers"].get("authorization") == "Bearer tok-1" and "cookie" not in up[-1]["headers"]
    box["expire_once"] = True
    st, h, data = _get(port, "/browser/api/health")
    assert st == 200 and box["logins"] == 2, "a 401 from the upstream: logged in again, the call made once more"
    hits = [s for s in box["seen"] if s["path"] == "/api/health"]
    assert hits[-1]["headers"]["authorization"] == "Bearer tok-2"
    st, h, data = _post(port, "/browser/api/room/control/request", headers={"Origin": f"http://127.0.0.1:{port}"})
    assert st == 204, (st, data)
    st, h, data = _post(port, "/browser/api/room/control/request", headers={"Origin": "https://evil.example"})
    assert st == 403, "a POST from another origin never reaches the upstream"
    st, h, data = _get(port, "/browser/api/../api/login")
    assert st in (400, 404) and not any(s["path"].endswith("/login") and s["method"] == "GET" for s in box["seen"]), "no path tricks"
    before = len(box["seen"])
    for site in ("cross-site", "same-site"):   # another site's <img> or no-cors fetch: no Origin on a GET, but Sec-Fetch-Site
        st, h, data = _get(port, "/browser/api/health", headers={"Sec-Fetch-Site": site})
        assert st == 403, site
    assert len(box["seen"]) == before, "refused before the upstream"
    st, h, data = _get(port, "/browser/api/nothing")
    assert st == 404
    assert "tok-" not in (data or b"").decode(), "the member token is never in an answer to the page"


def test_without_a_configured_stream_or_with_a_dead_upstream_the_page_is_told_plainly(tmp_path, neko):
    off = _afos(tmp_path)
    try:
        port = off.server_address[1]
        st, h, data = _get(port, "/browser/api/health")
        assert st == 503 and "no Z8 browser stream" in json.loads(data)["error"], data
        with pytest.raises(wsock.HandshakeFailed) as e:
            wsock.connect("127.0.0.1", port, "/browser/ws", origin=f"http://127.0.0.1:{port}", host_header=f"127.0.0.1:{port}")
        assert e.value.status == 503
        assert off.RequestHandlerClass.app.dock_view()["z8"]["stream"] is False
    finally:
        off.shutdown()
    dead = _afos(tmp_path / "d", neko_url="http://127.0.0.1:9", neko_creds=_creds(tmp_path / "d"))
    try:
        port = dead.server_address[1]
        st, h, data = _get(port, "/browser/api/health")
        assert st == 502 and "not reachable" in json.loads(data)["error"], data
        with pytest.raises(wsock.HandshakeFailed) as e:
            wsock.connect("127.0.0.1", port, "/browser/ws", origin=f"http://127.0.0.1:{port}", host_header=f"127.0.0.1:{port}")
        assert e.value.status == 502
        assert dead.RequestHandlerClass.app.dock_view()["z8"]["stream"] is True, "configured, whether or not it answers now"
    finally:
        dead.shutdown()
    nocreds = _afos(tmp_path / "n", neko_url=f"http://127.0.0.1:{neko.server_address[1]}", neko_creds=str(tmp_path / "n" / "missing.json"))
    try:
        st, h, data = _get(nocreds.server_address[1], "/browser/api/health")
        assert st == 503 and "credential" in json.loads(data)["error"], data
        assert neko.box["logins"] == 0
    finally:
        nocreds.shutdown()
    wrong = _afos(tmp_path / "w", neko_url=f"http://127.0.0.1:{neko.server_address[1]}", neko_creds=_creds(tmp_path / "w", {"username": "afos", "password": "nope"}))  # pragma: allowlist secret (a field name / fake test value)
    try:
        st, h, data = _get(wrong.server_address[1], "/browser/api/health")
        assert st == 502 and "refused the credential" in json.loads(data)["error"], data
    finally:
        wrong.shutdown()


def test_the_splice_carries_bytes_both_ways_across_a_tls_side_and_ends_when_one_side_closes(tmp_path):
    """The public listener (design §4) hands the splice a TLS socket: decrypted bytes the selector cannot see (pending()) must
    pass too, and a TLS side that would block is no close."""
    import socket
    import ssl
    import subprocess
    crt, key = str(tmp_path / "c.crt"), str(tmp_path / "c.key")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-keyout", key,
                    "-out", crt, "-days", "2", "-subj", "/CN=afos.example.org", "-addext", "subjectAltName=DNS:afos.example.org"],
                   check=True, capture_output=True)
    lst = socket.create_server(("127.0.0.1", 0))
    sctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    sctx.load_cert_chain(crt, key)
    box = {}

    def accept():
        raw, _ = lst.accept()
        box["page"] = sctx.wrap_socket(raw, server_side=True)
    t = threading.Thread(target=accept)
    t.start()
    cctx = ssl.create_default_context(cafile=crt)
    client = cctx.wrap_socket(socket.create_connection(lst.getsockname()), server_hostname="afos.example.org")
    t.join(5)
    up_a, up_b = socket.socketpair()   # up_a: the splice's upstream side; up_b: the fake neko
    done = threading.Thread(target=browserproxy.splice, args=(box["page"], up_a))
    done.start()
    big = os.urandom(300_000)
    client.sendall(big)
    got = b""
    up_b.settimeout(5)
    while len(got) < len(big):
        got += up_b.recv(65536)
    assert got == big, "page → upstream, every byte"
    up_b.sendall(big[::-1])
    back = b""
    client.settimeout(5)
    while len(back) < len(big):
        back += client.recv(65536)
    assert back == big[::-1], "upstream → page, every byte"
    up_b.close()
    done.join(5)
    assert not done.is_alive(), "the upstream's close ends the splice"
    client.close()
    lst.close()


def test_the_neko_client_reads_its_credential_fresh_and_keeps_the_token_in_memory_only(tmp_path):
    p = _creds(tmp_path)
    n = browserproxy.Neko("http://127.0.0.1:9/", p)
    assert n.url == "http://127.0.0.1:9" and n.configured() and n.creds() == ("afos", "s3cret-neko-admin")
    assert stat.S_IMODE(os.stat(p).st_mode) == 0o600
    os.remove(p)
    assert n.creds() is None, "read at request time: a revoked file is gone at once"
    assert browserproxy.Neko("", p).configured() is False
    for bad in ("ftp://x", "http://", "not a url", "http://host/path"):
        assert browserproxy.Neko(bad, p).configured() is False, bad
    assert browserproxy.Neko("http://127.0.0.1:8090", p).configured() is True
    (tmp_path / "junk.json").write_text("{not json")
    assert browserproxy.Neko("http://127.0.0.1:8090", str(tmp_path / "junk.json")).creds() is None
    (tmp_path / "half.json").write_text(json.dumps({"username": "afos"}))
    assert browserproxy.Neko("http://127.0.0.1:8090", str(tmp_path / "half.json")).creds() is None


def test_the_config_takes_the_stream_from_the_environment_or_the_flags(monkeypatch, tmp_path):
    for k in ("AOS_NEKO_URL", "AOS_NEKO_CREDS"):
        monkeypatch.delenv(k, raising=False)
    cfg = server.config_from_args(["--port", "0", "--state-dir", str(tmp_path / "s")])
    assert (cfg.neko_url, cfg.neko_creds) == ("", "")
    cfg = server.config_from_args(["--port", "0", "--neko-url", "http://127.0.0.1:8090", "--neko-creds", "/x/neko.json"])
    assert (cfg.neko_url, cfg.neko_creds) == ("http://127.0.0.1:8090", "/x/neko.json")
    monkeypatch.setenv("AOS_NEKO_URL", "http://127.0.0.1:8091")
    cfg = server.config_from_args(["--port", "0"])
    assert cfg.neko_url == "http://127.0.0.1:8091" and cfg.neko_creds == ""
    assert server.neko_creds_for(cfg) == os.path.join(cfg.home, ".config", "afos", "neko.json"), "the live default: ~/.config/afos/neko.json"
    assert server.neko_creds_for(server.Config(fleet_root="/f", home="/h", state_dir="/s", neko_url="http://127.0.0.1:8090", neko_creds="/given")) == "/given"
    assert server.neko_creds_for(server.Config(fleet_root="/f", home="/h", state_dir="/s")) == "", "no stream: no credential file to read"
