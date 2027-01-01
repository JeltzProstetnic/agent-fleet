"""The public listener (CFG-1302 S4, design §1 and §4 "Listeners and the loopback rule"): 127.0.0.1:<public port> with TLS
ending here, a PROXY v1 line first, and the passkey gate — every route but the login assets answers 401 without a session,
the hands doors, the caller API and the Windows host actions answer 404, POSTs need the public Origin, a session is a
`__Host-afos` cookie with the design's flags. :8431 keeps today's behaviour exactly. Off unless configured.

The client here does what the VPS relay and a browser do together: the PROXY line, then TLS (the test's own certificate
for afos.example.org), then HTTP; the authenticator is tests/webauthn_fixture.py (keys from the box's openssl)."""
import http.client
import json
import os
import socket
import ssl
import subprocess
import threading
import time

import pytest

import server
from aos import auth as authmod
from aos import publicsrv
from webauthn_fixture import ALGS, ORIGIN, RP_ID, UP, Authenticator

PROXY = b"PROXY TCP4 203.0.113.5 10.0.0.1 51000 8441\r\n"
HANDS = ("/api/hands", "/api/hands/ext", "/api/hands/status")
HOST_POSTS = ("/api/hands/call", "/api/hands/resume") + server.HOST_ACTIONS


def _cert(d, name="afos.example.org"):
    os.makedirs(d, exist_ok=True)
    crt, key = os.path.join(d, f"{name}.crt"), os.path.join(d, f"{name}.key")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-keyout", key,
                    "-out", crt, "-days", "2", "-subj", f"/CN={name}", "-addext", f"subjectAltName=DNS:{name}"], check=True, capture_output=True)
    return crt, key


@pytest.fixture(scope="module")
def tls(tmp_path_factory):
    return _cert(str(tmp_path_factory.mktemp("tls")))


def _fleet(tmp_path):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "dms" / "catalogs").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n")
    return fleet


def _config(tmp_path, **extra):
    # host_actions=False: a test copy, as config_from_args makes every instance but the live :8431 — nothing here acts on the host
    return server.Config(fleet_root=str(_fleet(tmp_path)), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                         model_url="http://127.0.0.1:9", brain="openai", host_actions=False, **extra)


@pytest.fixture
def pub(tmp_path, tls):
    cfg = _config(tmp_path, public_port=0, public_origin=ORIGIN, tls_cert=tls[0], tls_key=tls[1])
    httpd = server.make_server(cfg)
    pubsrv = server.make_public(cfg, httpd)
    assert pubsrv is not None and pubsrv.public is True
    for s in (httpd, pubsrv):
        threading.Thread(target=s.serve_forever, daemon=True).start()
    app = httpd.RequestHandlerClass.app
    yield {"cfg": cfg, "port": pubsrv.server_address[1], "plain": httpd.server_address[1], "app": app, "auth": app.public.auth, "crt": tls[0]}
    pubsrv.shutdown()
    httpd.shutdown()


class Client:
    """PROXY line, then TLS to afos.example.org, then one HTTP/1.1 request; keeps the cookies the server sets."""

    def __init__(self, port, crt):
        self.port, self.jar = port, {}
        self.ctx = ssl.create_default_context(cafile=crt)

    def raw(self, proxy=PROXY, tls=True):
        s = socket.create_connection(("127.0.0.1", self.port), timeout=10)
        if proxy:
            s.sendall(proxy)
        return self.ctx.wrap_socket(s, server_hostname="afos.example.org") if tls else s

    def request(self, method, path, body=None, headers=None, proxy=PROXY, cookies=True):
        hdr = {"Host": "afos.example.org", "Connection": "close"}
        if body is not None:
            body = json.dumps(body).encode() if not isinstance(body, bytes) else body
            hdr.update({"Content-Type": "application/json", "Content-Length": str(len(body))})
        if cookies and self.jar:
            hdr["Cookie"] = "; ".join(f"{k}={v}" for k, v in self.jar.items())
        hdr.update(headers or {})
        s = self.raw(proxy)
        try:
            s.sendall(f"{method} {path} HTTP/1.1\r\n".encode() + b"".join(f"{k}: {v}\r\n".encode() for k, v in hdr.items()) + b"\r\n" + (body or b""))
            r = http.client.HTTPResponse(s, method=method)
            r.begin()
            data = r.read()
            for c in r.headers.get_all("Set-Cookie") or []:
                name, _, rest = c.partition("=")
                value = rest.split(";")[0]
                if value:
                    self.jar[name] = value
                else:
                    self.jar.pop(name, None)
            return r.status, r.headers, data
        finally:
            s.close()

    def get(self, path, **kw):
        return self.request("GET", path, **kw)

    def post(self, path, body=None, origin=ORIGIN, **kw):
        hdr = dict(kw.pop("headers", {}) or {})
        if origin:
            hdr["Origin"] = origin
        return self.request("POST", path, body if body is not None else {}, headers=hdr, **kw)

    def j(self, method, path, **kw):
        st, h, data = (self.post if method == "POST" else self.get)(path, **kw)
        try:
            return st, json.loads(data or b"null")
        except ValueError:
            return st, data


def _enrol(c, pub, authn, kind="phone", label="test device", token=None):
    """The whole registration over the wire; returns (status, answer)."""
    tok = token or pub["auth"].enrol_token(label)
    st, ch = c.j("POST", "/auth/challenge", body={"flow": "register", "token": tok})
    assert st == 200, ch
    body = authn.register(ch["challenge"])
    body.update({"token": tok, "kind": kind, "label": label})
    return c.j("POST", "/auth/register", body=body)


def _login(c, authn, kind="phone", **over):
    st, ch = c.j("POST", "/auth/challenge", body={"flow": "login"})
    assert st == 200, ch
    body = authn.assertion(ch["challenge"], **over)
    body["kind"] = kind
    return c.j("POST", "/auth/login", body=body)


# ---- off by default, configuration ------------------------------------------------------------------------------------

def test_the_default_public_port_is_clear_of_the_other_loopback_services():
    """CFG-1311 S5 (cfg 2026-12-31): 127.0.0.1:8441 is a voice relay and :8440 another tunnel on the host — the
    public listener's default (where afos-tunnel.service lands the relay's 172.17.0.1:8441) must be another port."""
    from aos import publicsrv
    assert publicsrv.DEFAULT_PORT == 8445
    assert publicsrv.DEFAULT_PORT not in (8431, 8435, 8440, 8441, 8442)


def test_the_listener_is_off_unless_cert_key_and_origin_are_all_configured(tmp_path, tls, monkeypatch):
    for k in ("AOS_TLS_CERT", "AOS_TLS_KEY", "AOS_PUBLIC_ORIGIN", "AOS_PUBLIC_PORT", "AOS_RP_ID"):
        monkeypatch.delenv(k, raising=False)
    cfg = server.config_from_args(["--port", "0", "--state-dir", str(tmp_path / "s")])
    assert (cfg.tls_cert, cfg.tls_key, cfg.public_origin, cfg.public_port, cfg.rp_id) == ("", "", "", 8445, "")
    httpd = server.make_server(_config(tmp_path))
    try:
        assert server.make_public(cfg, httpd) is None and httpd.RequestHandlerClass.app.public is None
        s = socket.socket()
        s.settimeout(1)
        assert s.connect_ex(("127.0.0.1", 8445)) != 0, "nothing listens on 8445 after a default start"
        s.close()
    finally:
        httpd.server_close()
    for bad in ({"tls_cert": tls[0]}, {"tls_cert": tls[0], "tls_key": tls[1]}, {"public_origin": ORIGIN},
                {"tls_cert": tls[0], "tls_key": tls[1], "public_origin": "http://afos.example.org"},
                {"tls_cert": tls[0], "tls_key": tls[1], "public_origin": "https://afos.example.org/x"},
                {"tls_cert": tls[0], "tls_key": tls[1], "public_origin": ORIGIN, "rp_id": "example.net"},
                {"tls_cert": tls[0], "tls_key": tls[1], "public_origin": ORIGIN, "port": 8441, "public_port": 8441},
                {"tls_cert": "/nonexistent.crt", "tls_key": tls[1], "public_origin": ORIGIN}):
        with pytest.raises((ValueError, OSError)):
            cfg = _config(tmp_path, **bad)
            h = server.make_server(cfg)
            try:
                server.make_public(cfg, h)
            finally:
                h.server_close()
    cfg = server.config_from_args(["--port", "0", "--tls-cert", tls[0], "--tls-key", tls[1], "--public-origin", "HTTPS://AFOS.Example.org",
                                   "--public-port", "0", "--rp-id", "example.org"])
    assert (cfg.tls_cert, cfg.public_origin, cfg.public_port, cfg.rp_id) == (tls[0], "HTTPS://AFOS.Example.org", 0, "example.org")
    h = server.make_server(cfg)
    try:
        p = server.make_public(cfg, h)
        assert p is not None and h.RequestHandlerClass.app.public.origin == ORIGIN and h.RequestHandlerClass.app.public.rp_id == "example.org"
        p.server_close()
    finally:
        h.server_close()


# ---- the wire: PROXY, TLS -----------------------------------------------------------------------------------------------

def test_without_a_valid_proxy_line_the_connection_is_closed(pub):
    c = Client(pub["port"], pub["crt"])
    for first in (b"", b"GET / HTTP/1.1\r\nHost: afos.example.org\r\n\r\n", b"PROXY TCP4 999.0.0.1 10.0.0.1 1 2\r\n", b"PROXY UNKNOWN", b"x" * 200):
        with pytest.raises((ssl.SSLError, ConnectionError, OSError)):
            s = c.raw(proxy=first)   # a TLS handshake straight away, or after garbage: no server hello comes
            s.sendall(b"GET / HTTP/1.1\r\n\r\n")
            s.recv(1)
            raise ConnectionError("the server kept the connection open")
    s = c.raw(proxy=b"GET / HTTP/1.1\r\n", tls=False)
    s.settimeout(5)
    assert s.recv(10) == b"", "closed without a byte"
    s.close()


def test_the_client_address_is_taken_from_the_proxy_line_and_unknown_is_accepted(pub):
    c = Client(pub["port"], pub["crt"])
    authn = Authenticator("ES256")
    st, a = _enrol(c, pub, authn)
    assert st == 200, a
    st, me = c.j("GET", "/auth/me")
    assert st == 200 and me["ip"] == "203.0.113.5", me
    st, me = c.j("GET", "/auth/me", proxy=b"PROXY TCP6 2001:db8::7 2001:db8::1 40000 443\r\n")
    assert me["ip"] == "2001:db8::7"
    st, me = c.j("GET", "/auth/me", proxy=b"PROXY UNKNOWN\r\n")
    assert st == 200 and me["ip"] == "unknown"


def test_the_certificate_is_reloaded_when_its_files_change(pub, tmp_path):
    c = Client(pub["port"], pub["crt"])
    s = c.raw()
    before = s.getpeercert(binary_form=True)
    s.close()
    crt, key = _cert(str(tmp_path / "renewed"))
    time.sleep(0.02)
    for src, dst in ((crt, pub["cfg"].tls_cert), (key, pub["cfg"].tls_key)):
        with open(src, "rb") as fh:
            data = fh.read()
        with open(dst, "wb") as fh:
            fh.write(data)
    c2 = Client(pub["port"], crt)
    s = c2.raw()
    assert s.getpeercert(binary_form=True) != before, "the renewed certificate is served without a restart"
    s.close()


def _closed_within(sock, seconds, dribble):
    """Send `dribble` bytes one at a time, every 0.2 s, until the server closes the connection: the seconds it took, or None
    when it was still open after `seconds`."""
    import select
    t0 = time.monotonic()
    sock.settimeout(2)
    for b in dribble:
        try:
            sock.sendall(bytes([b]))
            if select.select([sock], [], [], 0.2)[0] and sock.recv(1) == b"":
                return time.monotonic() - t0
        except (ssl.SSLError, OSError):
            return time.monotonic() - t0
        if time.monotonic() - t0 > seconds:
            return None
    return None


def test_a_client_that_dribbles_its_headers_is_cut_off_at_the_deadline(pub, monkeypatch):
    """Review 2026-12-18 #5: only a per-read timeout of 120 s stood between a slow client and a thread held forever
    (12 s of dribbled headers were still answered). The PROXY line, the handshake and the request's line and headers now
    share one deadline per connection."""
    monkeypatch.setattr(publicsrv, "REQUEST_DEADLINE", 1.5)
    c = Client(pub["port"], pub["crt"])
    s = c.raw()
    s.sendall(b"GET /login HTTP/1.1\r\nHost: afos.example.org\r\n")
    took = _closed_within(s, 6, b"X-Slow: " + b"a" * 100)
    s.close()
    assert took is not None and took < 4, f"closed after {took} s, not at the 1.5 s deadline"


def test_a_body_that_dribbles_is_cut_off_too(pub, monkeypatch):
    monkeypatch.setattr(publicsrv, "BODY_GRACE", 1.0)
    monkeypatch.setattr(publicsrv, "MIN_BODY_RATE", 10 ** 9)
    c = Client(pub["port"], pub["crt"])
    s = c.raw()
    s.sendall(f"POST /auth/challenge HTTP/1.1\r\nHost: afos.example.org\r\nOrigin: {ORIGIN}\r\nContent-Type: application/json\r\n"
              f"Content-Length: 400\r\n\r\n".encode())
    took = _closed_within(s, 6, b'{"flow": "login", "pad": "' + b"a" * 100)
    s.close()
    assert took is not None and took < 4, f"closed after {took} s, not at the body's deadline"
    assert Client(pub["port"], pub["crt"]).post("/auth/challenge", {"flow": "login"})[0] == 200, "a client that sends its body at once is served"


def test_connections_beyond_the_listener_s_slots_are_closed_at_the_door(tmp_path, tls):
    cfg = _config(tmp_path, public_port=0, public_origin=ORIGIN, tls_cert=tls[0], tls_key=tls[1])
    httpd = server.make_server(cfg)
    assert publicsrv.MAX_CONNECTIONS == 32
    srv = publicsrv.PublicServer(0, httpd.RequestHandlerClass, publicsrv.TlsFiles(tls[0], tls[1]), max_connections=2)
    httpd.RequestHandlerClass.app.public.port = srv.server_address[1]
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        c = Client(srv.server_address[1], tls[0])
        held = [c.raw() for _ in range(2)]   # two connections past the handshake, saying nothing: two slots held
        time.sleep(0.2)
        with pytest.raises((ssl.SSLError, ConnectionError, OSError)):
            third = c.raw()   # the third is closed before any PROXY line is read: the handshake gets no answer
            third.settimeout(3)
            third.sendall(b"GET /login HTTP/1.1\r\nHost: afos.example.org\r\n\r\n")
            if third.recv(1) == b"":
                raise ConnectionError("closed")
            raise AssertionError("the third connection was served")
        held[0].close()
        time.sleep(0.3)
        assert c.get("/login")[0] == 200, "a freed slot serves the next connection"
        held[1].close()
    finally:
        srv.shutdown()
        srv.server_close()
        httpd.server_close()


def test_the_tls_context_allows_no_renegotiation_and_only_forward_secret_aead_suites(tls):
    """Review 2026-12-18 #6: OP_NO_RENEGOTIATION was unset and 61 suites incl. CBC/SHA1 were offered."""
    ctx = publicsrv.TlsFiles(*tls).context()
    assert ctx.options & ssl.OP_NO_RENEGOTIATION and ctx.minimum_version == ssl.TLSVersion.TLSv1_2
    ciphers = ctx.get_ciphers()
    assert 3 <= len(ciphers) <= 12, [c["name"] for c in ciphers]
    for c in ciphers:
        assert c["aead"] is True and c["protocol"] in ("TLSv1.2", "TLSv1.3"), c
        if c["protocol"] == "TLSv1.2":
            assert c["kea"] == "kx-ecdhe" and ("GCM" in c["name"] or "CHACHA20" in c["name"]), c


def test_the_public_origin_drops_the_default_port_and_the_server_header_names_no_python(pub):
    """Review 2026-12-18 #9: a browser's Origin never carries :443, so an origin configured with it would have failed every
    POST; and the Server header gave away the Python version."""
    assert publicsrv.origin_of("https://AFOS.Example.org:443") == "https://afos.example.org"
    assert publicsrv.origin_of("https://afos.example.org:8443") == "https://afos.example.org:8443"
    assert publicsrv.origin_of("https://[2001:db8::7]:443") == "https://[2001:db8::7]"
    c = Client(pub["port"], pub["crt"])
    st, h, _ = c.get("/login")
    assert st == 200 and h.get("Server") == "aos-shell/0.1", h.get("Server")
    import urllib.request
    with urllib.request.urlopen(f"http://127.0.0.1:{pub['plain']}/api/state", timeout=10) as r:
        assert r.headers.get("Server", "").startswith("aos-shell/0.1 Python/"), ":8431 unchanged"


# ---- the gate -----------------------------------------------------------------------------------------------------------

def test_every_route_but_the_login_assets_is_401_without_a_session(pub):
    c = Client(pub["port"], pub["crt"])
    # /browser/ws and /browser/api/…: the Z8 browser's stream behind the session (CFG-1302 S3, aos/browserproxy.py — "no session gives 401")
    for path in ("/", "/api/state", "/api/fleet-state", "/app.js", "/style.css", "/api/persona", "/open/x/y", "/lab/t/x", "/auth/me", "/auth/credentials", "/favicon.ico",
                 "/browser/ws", "/browser/api/health"):
        st, h, data = c.get(path)
        assert st == 401, (path, st)
        assert h.get("Strict-Transport-Security", "").startswith("max-age="), path
    st, h, data = c.get("/", headers={"Accept": "text/html,application/xhtml+xml", "Sec-Fetch-Mode": "navigate"})
    assert st == 401 and h.get("Content-Type", "").startswith("text/html") and b'id="login-go"' in data, "a navigation gets the login page, as a 401"
    st, h, data = c.get("/api/state")
    assert json.loads(data) == {"error": "sign in"}
    for path in ("/api/chat", "/api/signal", "/api/night", "/auth/logout", "/auth/lock", "/auth/enrol-link", "/auth/revoke"):
        st, _, _ = c.post(path, {})
        assert st == 401, (path, st)
    for path in ("/login", "/enrol", "/login.js", "/pubauth.js", "/phone.js"):
        st, h, data = c.get(path)
        assert st == 200 and len(data) > 100, (path, st)
        assert h.get("Content-Security-Policy", "").startswith("default-src 'self'")
    assert b"<script src=\"/login.js\"></script>" in c.get("/login")[2] and b'id="login-go"' in c.get("/enrol")[2]
    st, h, data = c.get("/login.js")
    assert h.get("Content-Type", "").startswith(("text/javascript", "application/javascript"))


def test_the_hands_doors_the_caller_api_and_the_host_actions_do_not_exist_on_the_public_listener(pub):
    c = Client(pub["port"], pub["crt"])
    for path in HANDS:
        assert c.get(path)[0] == 404, path
    for path in HOST_POSTS:
        assert c.post(path, {"id": "x"})[0] == 404, path
    assert c.post("/api/launch", {"id": "x"}, origin=None)[0] == 404, "404 before any other check"
    st, a = _enrol(c, pub, Authenticator("ES256"))
    assert st == 200, a
    for path in HANDS:   # … and with a session too: these doors answer only on :8431
        assert c.get(path)[0] == 404, path
    for path in HOST_POSTS:
        assert c.post(path, {"id": "x", "tab": 1})[0] == 404, path
    assert c.get("/api/state")[0] == 200, "the session itself works"


def _encodings(path):
    """The percent-encoded spellings of a path a gate reading the raw path lets through: one letter encoded, a slash encoded,
    the first segment encoded, and the letter double-encoded (which decodes once to a path that is no route at all)."""
    i = path.index("/", 1) + 1   # the first letter after /api/
    head, letter, tail = path[:i], path[i], path[i + 1:]
    return (f"{head}%{ord(letter):02X}{tail}", "%2F".join(path.rsplit("/", 1)), "/%61pi" + path[len("/api"):],
            f"{head}%25{ord(letter):02X}{tail}")


def test_the_hidden_doors_stay_hidden_under_percent_encoding(pub):
    """Review 2026-12-18 #1: the gate judged the raw path while do_GET routed on the decoded one, so /api/%68ands/ext
    answered 200 to a session and /api/%68ands with WebSocket headers 101. One decoded path for the gate and every route."""
    c = Client(pub["port"], pub["crt"])
    assert _enrol(c, pub, Authenticator("ES256"))[0] == 200
    assert c.get("/api/state")[0] == 200, "the session works"
    for door in HANDS:
        for path in _encodings(door):
            assert c.get(path)[0] == 404, (door, path)
    for door in HOST_POSTS:
        for path in _encodings(door):
            assert c.post(path, {"id": "x", "tab": 1})[0] == 404, (door, path)
    ws = {"Upgrade": "websocket", "Connection": "Upgrade", "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ==", "Sec-WebSocket-Version": "13",
          "Origin": "chrome-extension://abcdefghijklmnopabcdefghijklmnop"}
    for path in ("/api/hands", "/api/%68ands", "/%61pi/hands", "/api/hands%2F"):
        st, h, _ = c.get(path, headers=ws)
        assert st == 404 and h.get("Upgrade") is None, (path, st)
    # :8431 is unchanged: it routes on the decoded path as before
    import urllib.request
    with urllib.request.urlopen(f"http://127.0.0.1:{pub['plain']}/api/%68ands/ext", timeout=10) as r:
        assert r.status == 200 and json.loads(r.read()) == {"paired": False}


def test_a_post_needs_the_public_origin(pub):
    c = Client(pub["port"], pub["crt"])
    assert c.post("/auth/challenge", {"flow": "login"}, origin=None)[0] == 403
    assert c.post("/auth/challenge", {"flow": "login"}, origin="https://evil.example.org")[0] == 403
    assert c.post("/auth/challenge", {"flow": "login"}, origin="http://afos.example.org")[0] == 403
    assert c.post("/auth/challenge", {"flow": "login"}, origin="null")[0] == 403
    st, h, data = c.post("/auth/challenge", {"flow": "login"})
    assert st == 200
    assert c.get("/api/state", headers={"Host": "evil.example.org"})[0] == 403, "the DNS-rebinding guard stays in front"


def test_the_plain_listener_is_unchanged(pub):
    base = f"http://127.0.0.1:{pub['plain']}"
    import urllib.request
    import urllib.error
    with urllib.request.urlopen(base + "/api/state", timeout=10) as r:
        assert r.status == 200 and "Strict-Transport-Security" not in r.headers, "no session, no HSTS on loopback"
    with urllib.request.urlopen(base + "/auth/me", timeout=10) as r:
        assert json.loads(r.read()) == {"public": False}
    with urllib.request.urlopen(base + "/api/hands/ext", timeout=10) as r:
        assert json.loads(r.read()) == {"paired": False}, "the hands door is there as before"
    req = urllib.request.Request(base + "/auth/challenge", data=b"{}", headers={"Content-Type": "application/json"})
    with pytest.raises(urllib.error.HTTPError) as e:
        urllib.request.urlopen(req, timeout=10)
    assert e.value.code == 404, "the login routes live on the public listener only"
    req = urllib.request.Request(base + "/api/launch", data=b'{"id": "x"}', headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        assert r.status == 200 and "test copy" in json.loads(r.read())["error"], "a host action answers as before (a test copy refuses it)"


# ---- enrolment and login ------------------------------------------------------------------------------------------------

@pytest.mark.parametrize("alg", list(ALGS))
def test_enrol_then_login_for_each_algorithm(pub, alg):
    c = Client(pub["port"], pub["crt"])
    authn = Authenticator(alg)
    tok = pub["auth"].enrol_token("phone")
    st, ch = c.j("POST", "/auth/challenge", body={"flow": "register", "token": tok})
    assert st == 200 and ch["rp"] == {"id": RP_ID, "name": "AFOS"} and ch["user"]["id"] and [p["alg"] for p in ch["pubKeyCredParams"]] == [-7, -8, -257]
    assert ch["authenticatorSelection"] == {"residentKey": "required", "requireResidentKey": True, "userVerification": "required"} and ch["attestation"] == "none"
    assert c.jar.get(authmod.PRE_COOKIE), "the pre-login cookie the challenge is bound to"
    body = authn.register(ch["challenge"])
    body.update({"token": tok, "kind": "phone", "label": "my phone"})
    st, h, data = c.post("/auth/register", body)
    assert st == 200, data
    cookie = [x for x in h.get_all("Set-Cookie") if x.startswith(authmod.SESSION_COOKIE + "=")][0]
    value = cookie.split(";")[0].split("=", 1)[1]
    assert len(value) >= 43 and cookie == f"__Host-afos={value}; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=2592000"
    assert c.get("/api/state")[0] == 200 and c.get("/")[0] == 200
    st, me = c.j("GET", "/auth/me")
    assert st == 200 and me["public"] is True and me["kind"] == "phone" and me["label"] == "my phone" and me["cred"] == authn.id
    assert pub["auth"].credentials()[0]["alg"] == alg
    st, a = c.j("POST", "/auth/logout")
    assert st == 200 and authmod.SESSION_COOKIE not in c.jar and c.get("/api/state")[0] == 401
    st, a = _login(c, authn)
    assert st == 200 and a["ok"] is True, a
    assert c.get("/api/state")[0] == 200
    body = authn.register(ch["challenge"])
    body.update({"token": tok, "kind": "phone"})
    assert c.post("/auth/register", body)[0] in (401, 403), "the token was used, the challenge too"


def test_a_registration_needs_a_live_token_or_a_session(pub):
    c = Client(pub["port"], pub["crt"])
    authn = Authenticator("ES256")
    st, a = c.j("POST", "/auth/challenge", body={"flow": "register", "token": "nonsense"})
    assert st == 403, a
    st, a = c.j("POST", "/auth/challenge", body={"flow": "register"})
    assert st == 403, a
    st, a = c.j("POST", "/auth/challenge", body={"flow": "nonsense"})
    assert st == 400, a
    assert c.post("/auth/challenge", b"not json")[0] == 400
    tok = pub["auth"].enrol_token("x")
    pub["app"].public.auth.now = lambda: time.time() + authmod.ENROL_TTL + 5   # the link is 10 minutes old
    try:
        st, a = c.j("POST", "/auth/challenge", body={"flow": "register", "token": tok})
        assert st == 403
    finally:
        pub["app"].public.auth.now = time.time
    st, a = _enrol(c, pub, authn, token=tok)
    assert st == 200, a
    # a second passkey from the logged-in session, no token
    other = Authenticator("EdDSA")
    st, ch = c.j("POST", "/auth/challenge", body={"flow": "register"})
    assert st == 200
    body = other.register(ch["challenge"])
    body.update({"kind": "desktop", "label": "pc"})
    st, a = c.j("POST", "/auth/register", body=body)
    assert st == 200 and len(pub["auth"].credentials()) == 2


def test_bad_assertions_are_refused_over_the_wire(pub):
    c = Client(pub["port"], pub["crt"])
    authn = Authenticator("ES256")
    assert _enrol(c, pub, authn)[0] == 200
    c.j("POST", "/auth/logout")
    for over, why in (({"rp_id": "evil.example.org"}, "relying party"), ({"flags": UP}, "user verification"),
                      ({"origin": "https://evil.example.org"}, "origin"), ({"typ": "webauthn.create"}, "type"),
                      ({"signature": b"\x30\x06\x02\x01\x01\x02\x01\x01"}, "signature")):
        st, a = _login(c, authn, **over)
        assert st == 401 and why in a["error"], (over, a)
        assert c.get("/api/state")[0] == 401
    st, ch = c.j("POST", "/auth/challenge", body={"flow": "login"})
    body = Authenticator("ES256").assertion(ch["challenge"])
    body["kind"] = "phone"
    st, a = c.j("POST", "/auth/login", body=body)
    assert st == 401 and "unknown credential" in a["error"]
    # a reused challenge
    st, ch = c.j("POST", "/auth/challenge", body={"flow": "login"})
    body = authn.assertion(ch["challenge"])
    body["kind"] = "phone"
    assert c.j("POST", "/auth/login", body=body)[0] == 200
    c.j("POST", "/auth/logout")
    st, a = c.j("POST", "/auth/login", body=authn.assertion(ch["challenge"], kind="phone"))
    assert st == 401 and "challenge" in a["error"]
    # the challenge is bound to the pre-login cookie: another browser cannot use it
    st, ch = c.j("POST", "/auth/challenge", body={"flow": "login"})
    other = Client(pub["port"], pub["crt"])
    st, a = other.j("POST", "/auth/login", body=authn.assertion(ch["challenge"], kind="phone"))
    assert st == 401 and "challenge" in a["error"]
    assert pub["auth"].sessions() == [], "no session from any of it"
    for body in (b"[]", b"{", b"null", json.dumps({"id": 5}).encode()):
        assert c.post("/auth/login", body)[0] in (400, 401)


def test_a_phone_locks_behind_another_app_and_a_desktop_idles_out(pub):
    c = Client(pub["port"], pub["crt"])
    authn = Authenticator("ES256")
    assert _enrol(c, pub, authn, kind="phone")[0] == 200
    st, _, _ = c.post("/auth/lock", b"{}", headers={"Content-Type": "text/plain;charset=UTF-8"})   # what sendBeacon sends
    assert st == 200
    assert c.get("/api/state")[0] == 401, "locked: nothing answers until a fresh assertion"
    st, a = _login(c, authn, kind="phone")
    assert st == 200 and c.get("/api/state")[0] == 200, "the fingerprint again, a fresh session"
    assert len(pub["auth"].sessions()) == 1, "the locked session is gone, not kept beside the new one"
    pc = Client(pub["port"], pub["crt"])
    st, a = _login(pc, authn, kind="desktop")
    assert st == 200 and a["kind"] == "desktop" and pc.get("/api/state")[0] == 200
    store = pub["app"].public.auth
    real = time.time
    try:
        store.now = lambda: real() + 11 * 3600
        assert pc.get("/api/afos-alive")[0] == 200, "the hidden page's beat still answers …"
        store.now = lambda: real() + 13 * 3600
        assert pc.get("/api/state")[0] == 401, "… but did not count as activity: a desktop after 12 idle hours asks for the passkey again"
        assert c.get("/api/state")[0] == 401, "INF-259 M3(a) #1: a phone idle 12 h too"
    finally:
        store.now = real
    pc2 = Client(pub["port"], pub["crt"])
    assert _login(pc2, authn, kind="desktop")[0] == 200
    try:
        store.now = lambda: real() + 11 * 3600
        assert pc2.get("/api/state")[0] == 200, "a read within 12 h …"
        store.now = lambda: real() + 13 * 3600
        assert pc2.get("/api/state")[0] == 200, "… refreshed the session"
    finally:
        store.now = real
    st, a = _login(c, authn, kind="tablet")
    assert st == 200 and a["kind"] == "desktop", "an unknown kind gets the stricter rule"


def test_other_people_s_login_attempts_do_not_invalidate_a_fresh_challenge(pub):
    """Review 2026-12-18 #2 over the wire: 64 anonymous POST /auth/challenge used to push a victim's challenge out of the
    table. Now other cookies and addresses leave it alone, and one address is refused with 429 beyond its bucket."""
    c = Client(pub["port"], pub["crt"])
    authn = Authenticator("ES256")
    assert _enrol(c, pub, authn)[0] == 200
    c.j("POST", "/auth/logout")
    st, ch = c.j("POST", "/auth/challenge", body={"flow": "login"})
    assert st == 200
    for i in range(70):   # a flood: fresh cookies, distinct networks (the bucket is the /24, INF-259 M3(a) #3)
        other = Client(pub["port"], pub["crt"])
        assert other.j("POST", "/auth/challenge", body={"flow": "login"}, proxy=b"PROXY TCP4 198.51.%d.7 10.0.0.1 5 8441\r\n" % (i + 1))[0] == 200
    codes = [Client(pub["port"], pub["crt"]).j("POST", "/auth/challenge", body={"flow": "login"},
                                                proxy=b"PROXY TCP4 198.51.100.250 10.0.0.1 5 8441\r\n")[0] for _ in range(authmod.PER_IP + 3)]
    assert codes == [200] * authmod.PER_IP + [429] * 3, "one address, fresh cookies each time: its bucket, then 429"
    body = authn.assertion(ch["challenge"])
    body["kind"] = "phone"
    st, a = c.j("POST", "/auth/login", body=body)
    assert st == 200 and a["ok"] is True, "the victim's challenge survived all of it"


def test_adding_a_passkey_or_a_device_link_needs_a_passkey_check_within_five_minutes(pub):
    """Review 2026-12-18 #3: a session alone could add a permanent passkey (/auth/register) or mint a device link
    (/auth/enrol-link). Both now need the session's passkey check to be within FRESH; later it is 401 asking for it again,
    while the session itself goes on working."""
    c = Client(pub["port"], pub["crt"])
    authn = Authenticator("ES256")
    assert _enrol(c, pub, authn)[0] == 200
    store, real = pub["auth"], time.time
    try:
        store.now = lambda: real() + authmod.FRESH + 1
        assert c.get("/api/state")[0] == 200, "the session is valid …"
        st, a = c.j("POST", "/auth/challenge", body={"flow": "register"})
        assert st == 401 and a["reverify"] is True and "passkey" in a["error"], a
        body = Authenticator("EdDSA").register("any-challenge")
        body.update({"kind": "desktop", "label": "pc"})
        st, a = c.j("POST", "/auth/register", body=body)
        assert st == 401 and a["reverify"] is True, a
        st, a = c.j("POST", "/auth/enrol-link", body={"label": "deck"})
        assert st == 401 and a["reverify"] is True and store.enrol_tokens() == [], a
        assert len(store.credentials()) == 1
    finally:
        store.now = real
    assert _login(c, authn)[0] == 200, "the passkey again: a fresh session"
    st, ch = c.j("POST", "/auth/challenge", body={"flow": "register"})
    assert st == 200
    other = Authenticator("EdDSA")
    body = other.register(ch["challenge"])
    body.update({"kind": "desktop", "label": "pc"})
    assert c.j("POST", "/auth/register", body=body)[0] == 200 and len(store.credentials()) == 2
    st, link = c.j("POST", "/auth/enrol-link", body={"label": "deck"})
    assert st == 200 and link["url"].startswith(ORIGIN + "/enrol#t=")


def test_a_second_device_is_added_from_a_logged_in_session_and_revoked_there(pub):
    phone = Client(pub["port"], pub["crt"])
    a1 = Authenticator("ES256")
    assert _enrol(phone, pub, a1, label="phone")[0] == 200
    st, link = phone.j("POST", "/auth/enrol-link", body={"label": "deck"})
    assert st == 200 and link["url"].startswith(ORIGIN + "/enrol#t=") and link["expires_in"] == 600, link
    tok = link["url"].split("#t=", 1)[1]
    deck = Client(pub["port"], pub["crt"])
    a2 = Authenticator("RS256")
    st, a = _enrol(deck, pub, a2, kind="desktop", label="deck", token=tok)
    assert st == 200 and deck.get("/api/state")[0] == 200
    st, creds = phone.j("GET", "/auth/credentials")
    assert st == 200 and [(x["label"], x["alg"]) for x in creds["credentials"]] == [("phone", "ES256"), ("deck", "RS256")]
    assert all("spki" not in x for x in creds["credentials"]) and len(creds["sessions"]) == 2
    st, a = phone.j("POST", "/auth/revoke", body={"id": a2.id})
    assert st == 200 and a["ok"] is True
    assert deck.get("/api/state")[0] == 401 and phone.get("/api/state")[0] == 200
    assert _login(deck, a2)[0] == 401, "a revoked passkey cannot log in"
    st, a = phone.j("POST", "/auth/revoke", body={"id": "nope"})
    assert st == 404
    assert phone.post("/auth/nonsense", {})[0] == 404 and phone.get("/auth/nonsense")[0] == 404
