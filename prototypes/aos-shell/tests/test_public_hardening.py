"""The public listener's hardening after the exposure risk check (infrastructure INF-259, 2026-12-21), conditions M5 and M3:

- M5: the PROXY v1 line is taken only from the tunnel's local end (a TCP peer of 127.0.0.1) and only once per connection —
  whatever follows the first line is the TLS ClientHello, so a second PROXY line fails the handshake.
- M3(b): the negative cases — no PROXY line (test_public_listener.py), a forged second line, oversized headers and bodies, a
  slow client at every step (the PROXY line and the handshake too, not only the headers), a replayed or foreign-origin
  assertion, a counter of 0 after a counted one, a cloned credential id.
- M3(c), the owner's answer Q-M3C "Passkey every 15 min": on :8441 only, typing into a session, starting or stopping one, the PC's
  windows and the other high-impact verbs need a passkey check within auth.REAUTH (15 min); later the first one is 401 with
  `reverify` and the page touches the passkey once and sends it again. :8431 is unchanged.
- M3(d): the route table, read from server.py itself — every POST route is classified, and the hands doors, the caller API
  and the Windows host actions are the ones the public listener hides.

The client and the fixtures are test_public_listener.py's (PROXY line, then TLS, then HTTP)."""
import ast
import base64
import hashlib
import json
import os
import re
import socket
import ssl
import time
import urllib.error
import urllib.request

import pytest

import server
from aos import auth as authmod
from aos import proxyproto, publicsrv, webauthn
from test_public_listener import PROXY, Client, _closed_within, _enrol, _login, pub, tls  # noqa: F401 — fixtures
from webauthn_fixture import ORIGIN, Authenticator, b64u

SERVER_PY = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "server.py")


def _refused(fn):
    """True when the server closed the connection or failed the handshake instead of answering."""
    try:
        fn()
    except (ssl.SSLError, ConnectionError, OSError):
        return True
    return False


# ---- M5: the PROXY line from the tunnel's end, once ------------------------------------------------------------------

def test_a_connection_whose_tcp_peer_is_not_the_tunnel_s_end_is_closed_with_nothing_said(pub):
    """The listener is bound to 127.0.0.1, but anything on the box can connect from another loopback address (127.0.0.2 …);
    only the tunnel's local end, 127.0.0.1, may hand over a PROXY line."""
    c = Client(pub["port"], pub["crt"])

    def from_other(tls=True):
        s = socket.socket()
        s.settimeout(5)
        s.bind(("127.0.0.2", 0))
        s.connect(("127.0.0.1", pub["port"]))
        s.sendall(PROXY)
        if not tls:
            return s
        t = c.ctx.wrap_socket(s, server_hostname="afos.example.org")
        t.sendall(b"GET /login HTTP/1.1\r\nHost: afos.example.org\r\nConnection: close\r\n\r\n")
        if t.recv(1) == b"":
            raise ConnectionError("closed")
        return t

    assert _refused(from_other), "a peer of 127.0.0.2 with a valid PROXY line was served"
    s = from_other(tls=False)
    s.sendall(b"\x16\x03\x01\x00\x05hello")
    assert s.recv(10) == b"", "closed without a byte"
    s.close()
    assert c.get("/login")[0] == 200, "the tunnel's end (127.0.0.1) is served"


def test_a_second_proxy_line_is_never_taken_as_one(pub):
    """`PROXY TCP4 1.2.3.4 …` twice: the second line is where the ClientHello must be, so the handshake fails and the
    connection closes — it never replaces the first address. Inside TLS a PROXY line is no request either."""
    c = Client(pub["port"], pub["crt"])
    twice = b"PROXY TCP4 1.2.3.4 10.0.0.1 51000 8441\r\n" * 2

    def send_twice():
        s = c.raw(proxy=twice)
        s.sendall(b"GET /auth/me HTTP/1.1\r\nHost: afos.example.org\r\n\r\n")
        if s.recv(1) == b"":
            raise ConnectionError("closed")

    assert _refused(send_twice)
    s = c.raw(proxy=twice, tls=False)   # the second line read as a ClientHello: at most a TLS alert, then closed
    s.settimeout(5)
    got = b""
    while True:
        try:
            chunk = s.recv(4096)
        except ConnectionResetError:
            break
        if not chunk:
            break
        got += chunk
    s.close()
    assert b"HTTP" not in got and len(got) < 16, got
    assert _enrol(c, pub, Authenticator("ES256"))[0] == 200
    st, h, data = c.request("GET", "/auth/me", headers={})   # a normal request: the PROXY line's address
    assert st == 200 and json.loads(data)["ip"] == "203.0.113.5"
    s = c.raw()
    s.sendall(b"PROXY TCP4 6.6.6.6 10.0.0.1 1 8441\r\nGET /auth/me HTTP/1.1\r\nHost: afos.example.org\r\nCookie: "
              + "; ".join(f"{k}={v}" for k, v in c.jar.items()).encode() + b"\r\nConnection: close\r\n\r\n")
    s.settimeout(5)
    got = b""
    while True:
        chunk = s.recv(4096)
        if not chunk:
            break
        got += chunk
    s.close()
    assert b"6.6.6.6" not in got and not got.startswith(b"HTTP/1.1 200"), got[:200]


def test_the_proxy_line_reader_takes_exactly_one_line_and_leaves_the_rest(tmp_path):
    a, b = socket.socketpair()
    try:
        a.sendall(PROXY + PROXY + b"\x16\x03\x01")
        assert proxyproto.read_peer(b).src_ip == "203.0.113.5"
        b.settimeout(1)
        assert b.recv(100) == PROXY + b"\x16\x03\x01", "the second line stays in the socket for the TLS layer"
    finally:
        a.close()
        b.close()


# ---- M3(b): slow clients at every step --------------------------------------------------------------------------------

def test_a_client_that_dribbles_its_proxy_line_is_cut_off_at_the_deadline(pub, monkeypatch):
    """The PROXY line was read with a 10 s timeout per byte and the deadline checked only after it: one byte every few
    seconds held the connection's thread for minutes. The deadline now bounds every read of the line."""
    monkeypatch.setattr(publicsrv, "REQUEST_DEADLINE", 1.5)
    s = socket.create_connection(("127.0.0.1", pub["port"]), timeout=10)
    took = _closed_within(s, 6, PROXY)
    s.close()
    assert took is not None and took < 4, f"closed after {took} s, not at the 1.5 s deadline"


def test_a_client_that_dribbles_its_client_hello_is_cut_off_at_the_deadline(pub, monkeypatch):
    monkeypatch.setattr(publicsrv, "REQUEST_DEADLINE", 1.5)
    ctx = ssl.create_default_context(cafile=pub["crt"])
    incoming, outgoing = ssl.MemoryBIO(), ssl.MemoryBIO()
    obj = ctx.wrap_bio(incoming, outgoing, server_hostname="afos.example.org")
    with pytest.raises(ssl.SSLWantReadError):
        obj.do_handshake()
    hello = outgoing.read()
    assert len(hello) > 60
    s = socket.create_connection(("127.0.0.1", pub["port"]), timeout=10)
    s.sendall(PROXY)
    took = _closed_within(s, 8, hello)
    s.close()
    assert took is not None and took < 4, f"closed after {took} s, not at the 1.5 s deadline"


# ---- M3(b): oversized headers and bodies ------------------------------------------------------------------------------

def _raw_status(c, head, body=b""):
    """Send a raw request; the status code, or None when the connection was closed unanswered."""
    s = c.raw()
    s.settimeout(10)
    try:
        s.sendall(head + body)
        first = b""
        while b"\r\n" not in first:
            chunk = s.recv(4096)
            if not chunk:
                break
            first += chunk
    except (ssl.SSLError, OSError):
        return None
    finally:
        s.close()
    m = re.match(rb"HTTP/1\.[01] (\d{3})", first)
    return int(m.group(1)) if m else None


def test_oversized_request_lines_and_headers_are_refused(pub):
    c = Client(pub["port"], pub["crt"])
    assert _raw_status(c, b"GET /" + b"a" * 70000 + b" HTTP/1.1\r\nHost: afos.example.org\r\n\r\n") in (414, None)
    assert _raw_status(c, b"GET /login HTTP/1.1\r\nHost: afos.example.org\r\nX-Big: " + b"a" * 70000 + b"\r\n\r\n") in (431, 400, None)
    many = b"".join(b"X-H%d: v\r\n" % i for i in range(120))
    assert _raw_status(c, b"GET /login HTTP/1.1\r\nHost: afos.example.org\r\n" + many + b"\r\n") in (431, None)
    assert _raw_status(c, b"GET /login HTTP/1.1\r\nHost: afos.example.org\r\nConnection: close\r\n\r\n") == 200


def test_a_body_over_its_route_s_cap_or_without_a_length_is_refused_before_it_is_read(pub):
    """On :8441 every POST names its length and stays under its route's cap (a JSON route 64 KB, an upload its own); a
    longer one is 413, a missing-number, negative or chunked one 411 — before the route reads a byte or runs."""
    c = Client(pub["port"], pub["crt"])
    assert _enrol(c, pub, Authenticator("ES256"))[0] == 200
    cookie = "; ".join(f"{k}={v}" for k, v in c.jar.items())

    def post(path, length, ctype="application/json", body=b"", extra=b""):
        head = (f"POST {path} HTTP/1.1\r\nHost: afos.example.org\r\nOrigin: {ORIGIN}\r\nCookie: {cookie}\r\n"
                f"Content-Type: {ctype}\r\nConnection: close\r\n").encode() + extra
        if length is not None:
            head += f"Content-Length: {length}\r\n".encode()
        return _raw_status(c, head + b"\r\n", body)

    assert post("/auth/challenge", 70000) == 413
    assert post("/api/signal", 70000) == 413, "a JSON route: 64 KB"
    assert post("/api/signal", "abc") == 411
    assert post("/api/signal", -5) == 411
    assert post("/api/signal", None, extra=b"Transfer-Encoding: chunked\r\n", body=b"2\r\n{}\r\n0\r\n\r\n") == 411
    assert post("/api/attach", 51 * 1024 * 1024, ctype="application/octet-stream", extra=b"X-File-Name: a.bin\r\n") == 413
    assert post("/api/signal", 2, body=b"{}") == 200, "a body within its cap is served"


# ---- M3(b): assertions: replayed, foreign origin, the counter, a cloned id --------------------------------------------

def test_a_replayed_assertion_and_a_foreign_origin_one_are_refused(pub):
    c = Client(pub["port"], pub["crt"])
    authn = Authenticator("ES256")
    assert _enrol(c, pub, authn)[0] == 200
    c.j("POST", "/auth/logout")
    st, ch = c.j("POST", "/auth/challenge", body={"flow": "login"})
    body = dict(authn.assertion(ch["challenge"]), kind="phone")
    assert c.j("POST", "/auth/login", body=body)[0] == 200
    c.j("POST", "/auth/logout")
    st, a = c.j("POST", "/auth/login", body=body)
    assert st == 401 and "challenge" in a["error"], ("the very same body again", a)
    for over in ({"origin": "https://evil.example.org"}, {"origin": "https://afos.example.org.evil.example"},
                 {"origin": "http://afos.example.org"}):
        st, ch = c.j("POST", "/auth/challenge", body={"flow": "login"})
        st, a = c.j("POST", "/auth/login", body=dict(authn.assertion(ch["challenge"], **over), kind="phone"))
        assert st == 401 and "origin" in a["error"], (over, a)
    assert c.get("/api/state")[0] == 401


def test_an_assertion_made_in_a_cross_origin_frame_is_refused():
    """clientDataJSON's crossOrigin true (and a topOrigin) means another site framed the ceremony: the origin field alone
    matches, so the verifier must look at crossOrigin too."""
    authn = Authenticator("ES256")
    cred = {"id": authn.id, "spki": base64.b64encode(authn.spki).decode(), "alg": -7, "counter": 0}
    for extra in ({"crossOrigin": True, "topOrigin": "https://evil.example.org"}, {"crossOrigin": True}, {"topOrigin": "https://evil.example.org"}):
        ad = authn.auth_data()
        cd = json.dumps({"type": "webauthn.get", "challenge": "c1", "origin": ORIGIN, **extra}).encode()
        body = {"id": authn.id, "authData": b64u(ad), "clientDataJSON": b64u(cd), "signature": b64u(authn.sign(ad + hashlib.sha256(cd).digest()))}
        with pytest.raises(webauthn.Refused, match="origin"):
            webauthn.check_assertion(cred, body, lambda ch: ch == "c1", ORIGIN, "afos.example.org")


def test_a_counter_of_zero_after_a_counted_login_is_refused_over_the_wire(pub):
    c = Client(pub["port"], pub["crt"])
    authn = Authenticator("ES256")
    assert _enrol(c, pub, authn)[0] == 200
    authn.counter = 5
    assert _login(c, authn)[0] == 200
    assert pub["auth"].credential(authn.id)["counter"] == 5
    for n in (0, 5, 4):
        authn.counter = n
        st, a = _login(c, authn)
        assert st == 401 and "counter" in a["error"], (n, a)
    authn.counter = 6
    assert _login(c, authn)[0] == 200


def test_a_cloned_credential_id_is_refused(pub):
    """A second key enrolled under an existing credential id is 409 and changes nothing; it cannot log in as that id."""
    c = Client(pub["port"], pub["crt"])
    real = Authenticator("ES256")
    assert _enrol(c, pub, real)[0] == 200
    clone = Authenticator("ES256")
    clone.cred_id = real.cred_id
    st, a = _enrol(Client(pub["port"], pub["crt"]), pub, clone, label="clone")
    assert st == 409, a
    creds = pub["auth"].credentials()
    assert len(creds) == 1 and creds[0]["label"] == "test device"
    other = Client(pub["port"], pub["crt"])
    st, a = _login(other, clone)
    assert st == 401 and "signature" in a["error"], a
    assert _login(other, real)[0] == 200


# ---- M3(c): a passkey check within 15 minutes for the high-impact verbs (Q-M3C) ----------------------------------------

HIGH_IMPACT = ("/api/chat", "/api/session/nope/send", "/api/session/nope/start", "/api/session/nope/answer",
               "/api/session/nope/release", "/api/session/nope/end", "/api/session/nope/loop", "/api/session/nope/jobs",
               "/api/session/nope/autocls", "/api/session/a%40wsl/send", "/api/night", "/api/autocls/settings",
               "/api/here",   # (/api/dock, /api/office, /api/opens, /api/assistant/devices: hidden on :8441, finding 5)
               # the review's finding 1: every POST outside the small allow-list, not a list of the dangerous ones
               "/api/persona", "/api/brain-url", "/api/basket", "/api/permission", "/api/persona-chat/x/send", "/browser/api/x",
               "/api/something-new")


def test_high_impact_verbs_need_a_passkey_check_within_fifteen_minutes(pub):
    assert authmod.REAUTH == 15 * 60
    c = Client(pub["port"], pub["crt"])
    authn = Authenticator("ES256")
    assert _enrol(c, pub, authn)[0] == 200
    store, real = pub["auth"], time.time
    try:
        store.now = lambda: real() + authmod.REAUTH - 30
        for path in HIGH_IMPACT:   # within the window: they just work (the route answers, whatever it says)
            st, _ = c.j("POST", path, body={})
            assert st != 401, (path, st)
        store.now = lambda: real() + authmod.REAUTH + 30
        assert c.get("/api/state")[0] == 200 and c.post("/api/signal", {"item": "x", "op": "open"})[0] == 200, \
            "the session itself and the allow-listed verbs go on working"
        for path in server.PUBLIC_OPEN_POSTS:
            st, _ = c.j("POST", path + ("x" if path.endswith("/") else ""), body={})
            assert st != 401, ("allow-listed", path, st)
        for path in HIGH_IMPACT:
            st, a = c.j("POST", path, body={"text": "hello"})
            assert st == 401 and a["reverify"] is True and "15 minutes" in a["error"], (path, st, a)
    finally:
        store.now = real
    assert _login(c, authn)[0] == 200, "one touch of the passkey …"
    try:
        store.now = lambda: real() + authmod.REAUTH - 30
        for path in HIGH_IMPACT:
            assert c.j("POST", path, body={})[0] != 401, ("… and the window starts again", path)
    finally:
        store.now = real


def test_the_plain_listener_asks_no_passkey_for_the_same_verbs(pub):
    base = f"http://127.0.0.1:{pub['plain']}"
    for path in ("/api/session/nope/send", "/api/night", "/api/chat"):
        req = urllib.request.Request(base + path, data=b"{}", headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                st = r.status
        except urllib.error.HTTPError as e:
            st = e.code
        assert st != 401, (path, st)


# ---- M3(d): the route table -------------------------------------------------------------------------------------------

def _routes():
    """Every path do_GET and do_POST compare against, read from server.py's own source: ("GET"|"POST", kind, string) with
    kind eq / startswith / endswith / regex, the named tuples expanded."""
    tree = ast.parse(open(SERVER_PY, encoding="utf-8").read())
    named = {n.targets[0].id: [e.value for e in n.value.elts] for n in tree.body
             if isinstance(n, ast.Assign) and len(n.targets) == 1 and isinstance(n.targets[0], ast.Name) and isinstance(n.value, ast.Tuple)
             and all(isinstance(e, ast.Constant) and isinstance(e.value, str) for e in n.value.elts)}
    out = set()
    for fn in ast.walk(tree):
        if not (isinstance(fn, ast.FunctionDef) and fn.name in ("do_GET", "do_POST")):
            continue
        method = fn.name[3:]
        for n in ast.walk(fn):
            if isinstance(n, ast.Compare) and isinstance(n.left, ast.Name) and n.left.id == "path":
                for c in n.comparators:
                    vals = [c] if isinstance(c, ast.Constant) else list(c.elts) if isinstance(c, ast.Tuple) else []
                    out |= {(method, "eq", v.value) for v in vals if isinstance(v, ast.Constant)}
                    if isinstance(c, ast.Name):
                        out |= {(method, "eq", v) for v in named[c.id]}
            if isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and isinstance(n.func.value, ast.Name) and n.func.value.id == "path":
                args = [a for x in n.args for a in ([x] if isinstance(x, ast.Constant) else getattr(x, "elts", []))]
                out |= {(method, n.func.attr, a.value) for a in args if isinstance(a, ast.Constant)}
            if isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr == "fullmatch" and \
                    any(isinstance(a, ast.Name) and a.id == "path" for a in n.args):
                out.add((method, "regex", n.args[0].value))
    return out


# every POST route the server has, classified: "hidden" — :8431 only (the hands doors, the caller API, the Windows host
# actions); "open" — the small allow-list of layout and page-automatic verbs, where the session is enough; "reauth" —
# everything else, a passkey check within 15 min on :8441 (Q-M3C, the review's finding 1). A new route fails this test
# until it is classified here.
OPEN_POSTS = ("/api/afos-alive", "/api/signal", "/api/site", "/api/layout", "/api/mosaic", "/api/edges", "/api/panes", "/api/chatw",
              "/api/empty", "/api/widget", "/api/web", "/api/firstrun", "/api/onboarded", "/api/desktops/add", "/api/role")
POST_TABLE = {
    "/api/hands/call": "hidden", "/api/hands/resume": "hidden",
    **{p: "hidden" for p in server.HOST_ACTIONS},
    # the review's finding 5 (the owner, Q-M3-HOST 2026-12-21: "no there is no use case for this"): the PC's docked browser and office
    # windows, the session opens shown on the PC and the voice assistant's tray devices do not exist on :8441
    **{p: "hidden" for p in ("/api/dock", "/api/office", "/api/opens", "/api/assistant/devices")},
    # the embedded office (CFG-1507, server.OFFICE_DOORS): the editor relay and its documents are :8431's — none of it on :8441 yet
    # (design §5: phone editing waits for the https/wss scheme question); CODE's WOPI calls have their own listener (review HIGH-1)
    **{p: "hidden" for p in ("/api/office-doc",)},   # C3: the editor relay itself lives on the office listener — no /office/ door on :8431 or :8441 (a plain 404 both sides)
    "/office/x": "reauth",   # C3: :8431's explicit 404 for the relay's old path is a plain route to the gate (nothing hidden, nothing open)
    **{p: "open" for p in OPEN_POSTS},
    **{f"/api/session/p/{v}": "reauth" for v in ("send", "start", "answer", "release", "loop", "autocls", "end", "jobs")},
    **{p: "reauth" for p in ("/api/chat", "/api/night", "/api/autocls/settings", "/api/here", "/api/answer", "/api/attach", "/api/basket", "/api/brain-url", "/api/chat-colours",
                             "/api/console", "/api/logo", "/api/logo/upload", "/api/people/email", "/api/people/group", "/api/people/merge",
                             "/api/permission", "/api/persona", "/api/persona-brain", "/api/photo-remove", "/api/pplx-model", "/api/reseed",
                             "/api/reset-layout", "/api/seed-reset", "/api/social", "/api/traits", "/api/voice", "/api/voice/settings",
                             "/api/web/settings", "/api/photo/x", "/api/persona-chat/p/send", "/api/persona-chat/p/new", "/browser/api/x",
                             "/api/scratchpad/x",   # a scratchpad's text to his file (CFG-1214): a passkey check within 15 min on :8441
                             "/api/scratchpads")},   # a new, empty scratchpad file from "+" (CFG-1713): the same
}
GET_HIDDEN = {"/api/hands", "/api/hands/ext", "/api/hands/status", "/api/dock", "/api/opens", "/api/assistant/devices", "/api/office-doc"}
GET_HIDDEN_PREFIXES = ()   # CFG-1507 C3: /office/ left the page's port for the office listener (make_office) — no prefix door remains on :8431 to hide


def _concrete(routes, method):
    """The table's paths stand for the server's: each eq route as itself, each prefix / suffix / regex as an example."""
    eq = {s for m, k, s in routes if m == method and k == "eq"}
    pre = {s for m, k, s in routes if m == method and k == "startswith"}
    suf = {s for m, k, s in routes if m == method and k == "endswith"}
    rex = [s for m, k, s in routes if m == method and k == "regex"]
    return eq, pre, suf, rex


def test_the_route_table_is_read_and_every_post_route_is_classified():
    routes = _routes()
    eq, pre, suf, rex = _concrete(routes, "POST")
    assert {"/api/chat", "/api/hands/call", "/api/launch", "/api/night", "/api/signal"} <= eq, "the enumeration found the routes"
    assert {"/api/session/", "/api/persona-chat/", "/api/photo/", "/api/desktops/", "/browser/api/"} <= pre
    assert rex and all(r.startswith("/api/session/") for r in rex)
    missing = sorted(p for p in eq if p not in POST_TABLE)
    assert missing == [], f"classify these POST routes in POST_TABLE: {missing}"
    for p in pre:
        assert any(t.startswith(p) for t in POST_TABLE), f"no example of the POST prefix {p}"
    verbs = {s.lstrip("/") for s in suf if s.startswith("/")} | {v for r in rex for v in re.findall(r"\(([a-z|]+)\)", r)[0].split("|")}
    for v in verbs - {"new", "send"}:
        assert f"/api/session/p/{v}" in POST_TABLE, f"the session verb {v} is not classified"


def test_the_public_listener_hides_exactly_the_hands_the_caller_api_and_the_host_actions(pub):
    public = pub["app"].public
    for path, cls in POST_TABLE.items():
        assert public.door("POST", path) == cls, (path, public.door("POST", path), cls)
    eq, pre, _, _ = _concrete(_routes(), "GET")
    for path in eq | {p + "x" for p in pre}:
        assert public.door("GET", path) == ("hidden" if path in GET_HIDDEN or path.startswith(("/api/hands/",) + GET_HIDDEN_PREFIXES) else "open"), path
    assert {p for p in eq if public.door("GET", p) == "hidden"} == GET_HIDDEN
    # over the wire, with a fresh session: each hidden door is 404 on :8441 …
    c = Client(pub["port"], pub["crt"])
    assert _enrol(c, pub, Authenticator("ES256"))[0] == 200
    for path in GET_HIDDEN | {p + "files/x" for p in GET_HIDDEN_PREFIXES}:
        assert c.get(path)[0] == 404, path
    for path, cls in POST_TABLE.items():
        if cls == "hidden":
            assert c.post(path, {"id": "x", "tab": 1})[0] == 404, path
    # … and answers on :8431
    base = f"http://127.0.0.1:{pub['plain']}"
    for path in GET_HIDDEN - {"/api/hands"}:   # (/api/hands is the extension's WebSocket: test_public_listener's wire tests)
        try:
            with urllib.request.urlopen(base + path, timeout=10) as r:
                st = r.status
        except urllib.error.HTTPError as e:
            st = e.code   # /api/hands/status wants the caller's key: 401 — there, unlike :8441's 404
        assert st in (200, 401), (path, st)
    for path, cls in POST_TABLE.items():
        if cls == "hidden":
            req = urllib.request.Request(base + path, data=b'{"tab": 1}', headers={"Content-Type": "application/json"})
            try:
                with urllib.request.urlopen(req, timeout=20) as r:
                    st = r.status
            except urllib.error.HTTPError as e:
                st = e.code
            assert st != 404, (path, st)


def test_the_proxy_line_reader_has_no_per_byte_timeout_beyond_the_deadline():
    """read_line takes the deadline: a socket that never sends is given up at it, not after HANDSHAKE_TIMEOUT per byte."""
    a, b = socket.socketpair()
    try:
        t0 = time.monotonic()
        with pytest.raises((OSError, ValueError)):
            proxyproto.read_peer(b, deadline=time.monotonic() + 0.3)
        assert time.monotonic() - t0 < 2
    finally:
        a.close()
        b.close()


def test_each_proxy_line_read_waits_at_most_the_handshake_step_not_the_whole_deadline():
    """The review's finding 6: every recv of the PROXY line waits min(HANDSHAKE_TIMEOUT, what is left of the deadline)."""
    a, b = socket.socketpair()
    try:
        b.settimeout(0.3)   # the step (HANDSHAKE_TIMEOUT on the listener)
        t0 = time.monotonic()
        with pytest.raises(OSError):
            proxyproto.read_peer(b, deadline=time.monotonic() + 100)
        assert time.monotonic() - t0 < 2, "the step, not the 100 s deadline"
    finally:
        a.close()
        b.close()


# ---- the review's findings 2, 4, 7, 8 and the session-ticket suspicion -----------------------------------------------

def test_one_proxy_address_holds_at_most_four_connections_and_others_are_not_affected(pub):
    """Finding 2: 32 slots for the world let one source lock every login out. Per PROXY address PER_SOURCE (4) at once,
    counted after the PROXY line; the 32 stay as the backstop."""
    assert publicsrv.PER_SOURCE == 4
    c = Client(pub["port"], pub["crt"])
    mine = b"PROXY TCP4 198.51.100.9 10.0.0.1 5000 8441\r\n"
    held = [c.raw(proxy=mine) for _ in range(publicsrv.PER_SOURCE)]
    time.sleep(0.2)

    def fifth():
        s = c.raw(proxy=mine)
        s.settimeout(3)
        s.sendall(b"GET /login HTTP/1.1\r\nHost: afos.example.org\r\nConnection: close\r\n\r\n")
        if s.recv(1) == b"":
            raise ConnectionError("closed")

    assert _refused(fifth), "a fifth connection from the same address is closed"
    assert c.get("/login")[0] == 200, "another address is served meanwhile"
    held[0].close()
    time.sleep(0.3)
    assert c.get("/login", proxy=mine)[0] == 200, "a freed one serves the next from that address"
    for s in held[1:]:
        s.close()


def test_the_public_path_writes_one_journal_line_per_refusal_issue_and_failure_and_never_a_secret(pub, capsys):
    """Finding 4: nothing was logged on the public path. One line each — address, method, path, status, reason."""
    c = Client(pub["port"], pub["crt"])
    authn = Authenticator("ES256")
    assert c.get("/api/state?x=1")[0] == 401
    assert _enrol(c, pub, authn)[0] == 200
    c.j("POST", "/auth/logout")
    st, ch = c.j("POST", "/auth/challenge", body={"flow": "login"})
    c.j("POST", "/auth/login", body=dict(authn.assertion(ch["challenge"], origin="https://evil.example.org"), kind="phone"))
    s = socket.create_connection(("127.0.0.1", pub["port"]), timeout=5)
    s.sendall(b"GET / HTTP/1.1\r\n\r\n")
    s.recv(10)
    s.close()
    time.sleep(0.3)
    lines = [ln for ln in capsys.readouterr().err.splitlines() if ln.startswith("afos-public:")]
    text = "\n".join(lines)
    assert "afos-public: 203.0.113.5 GET /api/state 401 sign in" in text, text
    assert any("POST /auth/register 200 session issued" in ln for ln in lines), text
    assert any("203.0.113.5 POST /auth/login 401 wrong origin" in ln for ln in lines), text
    assert any(ln.startswith("afos-public: 127.0.0.1 - - closed") and "PROXY" in ln for ln in lines), text
    for v in list(c.jar.values()) + [ch["challenge"]]:
        assert v not in text, "a cookie or a challenge in the journal"
    assert "x=1" not in text, "the path, never its query"


def test_a_half_written_certificate_renewal_keeps_the_last_good_context(tmp_path, capsys):
    """Finding 7: a moment where the new certificate and the old key disagree made context() raise on every connection.
    Now the last good context serves on, one journal line says why, and the next consistent pair is taken."""
    import shutil
    from test_public_listener import _cert
    crt, key = _cert(str(tmp_path / "a"))
    tf = publicsrv.TlsFiles(crt, key)
    good = tf.context()
    other_crt, other_key = _cert(str(tmp_path / "b"))
    time.sleep(0.02)
    shutil.copy(other_crt, crt)   # the certificate is new, the key still the old one
    assert tf.context() is good and tf.context() is good
    err = [ln for ln in capsys.readouterr().err.splitlines() if ln.startswith("afos-public:")]
    assert len(err) == 1 and "keeps the last good TLS context" in err[0], err
    shutil.copy(other_key, key)
    fresh = tf.context()
    assert fresh is not good, "the consistent pair is loaded"


def test_a_registration_with_an_rsa_key_under_2048_bits_is_refused():
    """Finding 8: no minimum RSA size at registration."""
    small = Authenticator("RS256", rsa_bits=1024)
    with pytest.raises(webauthn.Refused, match="too small"):
        webauthn.check_registration(small.register("c1"), lambda ch: ch == "c1", ORIGIN, "afos.example.org")
    ok = Authenticator("RS256")
    assert webauthn.check_registration(ok.register("c2"), lambda ch: ch == "c2", ORIGIN, "afos.example.org")["alg"] == -257


def test_the_tls_context_issues_no_session_tickets(tls):
    """The review's suspicion: TLS 1.3 tickets under a per-process key — OP_NO_TICKET costs nothing."""
    assert publicsrv.TlsFiles(*tls).context().options & ssl.OP_NO_TICKET
