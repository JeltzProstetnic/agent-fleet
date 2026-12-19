"""The Z8 browser's stream through AFOS (CFG-1302 S3, design §2.2): neko — the screenless browser's WebRTC server on the Z8,
loopback :8090 — is reached by the page only through AFOS, under /browser/: `/browser/ws` is neko's signalling WebSocket, spliced
byte for byte (RFC 6455 frames are opaque here: no parsing, no re-framing), `/browser/api/<rest>` its REST API. AFOS logs in with
neko's member credential — a 0600 JSON file {"username", "password"} read at request time, never the page's — keeps the session  # pragma: allowlist secret (a field name / fake test value)
token in memory and adds it upstream (`?token=` on the WebSocket, `Authorization: Bearer` on the API; cookies are off in our neko),
so the page never holds it. Nothing of the page travels upstream: its cookies, its Origin and Referer are dropped (neko accepts a
WebSocket without an Origin as a non-browser client). Behind the AFOS session: on :8431 the loopback trust, on the public listener
the passkey gate (401 without a session — aos/authroutes.py runs before any route). The page's Origin must be one of AFOS's own
(aos/origins.py): a foreign one is 403 before the upstream is asked. Unconfigured (no AOS_NEKO_URL): 503. The upstream silent:
502. An upstream 401 renews the token once. The media itself never passes here: WebRTC goes from the page to neko's UDP mux on the
LAN (design §2.2 "media direct on the LAN")."""
import http.client
import json
import os
import selectors
import socket
import ssl
import threading
import urllib.parse

DEFAULT_TIMEOUT = 10.0
MAX_BODY = 256 * 1024          # an API body from the page (no file uploads yet — those are a later slice)
MAX_HEAD = 16 * 1024           # the upstream's upgrade answer
UNCONFIGURED = "no Z8 browser stream is configured (AOS_NEKO_URL)"
NO_CREDS = "the Z8 browser's credential file is missing or unreadable (AOS_NEKO_CREDS, 0600 JSON with username and password)"  # pragma: allowlist secret (a field name / fake test value)
UNREACHABLE = "the Z8 browser's stream is not reachable"
REFUSED = "the Z8 browser's stream refused the credential"
# never forwarded, either way (hop-by-hop, the page's identity, the upstream's cookie)
DROP = frozenset(("connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailers", "transfer-encoding",
                  "upgrade", "set-cookie", "cookie", "host", "content-length", "authorization", "origin", "referer", "sec-websocket-key",
                  "sec-websocket-accept", "sec-websocket-extensions", "sec-websocket-protocol", "sec-websocket-version"))


class NoCreds(Exception):
    pass


class Refused(Exception):
    pass


class Unreachable(Exception):
    pass


def url_of(text):
    """A bare http(s) origin for the upstream — scheme://host[:port], no path — or ""."""
    try:
        u = urllib.parse.urlsplit((text or "").strip())
    except ValueError:
        return ""
    if u.scheme not in ("http", "https") or not u.hostname or u.path not in ("", "/") or u.query or u.fragment or u.username:
        return ""
    try:
        port = u.port
    except ValueError:
        return ""
    host = f"[{u.hostname}]" if ":" in u.hostname else u.hostname
    return f"{u.scheme}://{host}" + (f":{port}" if port else "")


def api_path(rest):
    """`/browser/api/<rest>` → neko's `/api/<rest>`, or None for anything that is not a plain path below /api/ (a dot segment, an
    absolute path, an empty one)."""
    if not isinstance(rest, str) or not rest or rest.startswith("/") or "\\" in rest:
        return None
    parts = rest.split("/")
    if any(p in ("", ".", "..") for p in parts):
        return None
    return "/api/" + rest


class Neko:
    def __init__(self, url, creds_file, timeout=DEFAULT_TIMEOUT):
        self.url, self.creds_file, self.timeout = url_of(url), creds_file or "", timeout
        u = urllib.parse.urlsplit(self.url) if self.url else None
        self.host = u.hostname if u else ""
        self.port = (u.port or (443 if u.scheme == "https" else 80)) if u else 0
        self.tls = bool(u and u.scheme == "https")
        self._token, self._lock = None, threading.Lock()

    def configured(self):
        return bool(self.url)

    def creds(self):
        """(username, password) from the 0600 file, read fresh every time (a revoked file is gone at once), or None."""
        try:
            with open(self.creds_file, encoding="utf-8") as fh:
                d = json.load(fh)
        except (OSError, ValueError):
            return None
        if not isinstance(d, dict) or not isinstance(d.get("username"), str) or not isinstance(d.get("password"), str) or not d["username"]:  # pragma: allowlist secret (a field name / fake test value)
            return None
        return d["username"], d["password"]  # pragma: allowlist secret (a field name / fake test value)

    def _conn(self):
        cls = http.client.HTTPSConnection if self.tls else http.client.HTTPConnection
        return cls(self.host, self.port, timeout=self.timeout)

    def login(self):
        c = self.creds()
        if c is None:
            raise NoCreds(NO_CREDS)
        body = json.dumps({"username": c[0], "password": c[1]}).encode()  # pragma: allowlist secret (a field name / fake test value)
        try:
            conn = self._conn()
            conn.request("POST", "/api/login", body=body, headers={"Content-Type": "application/json", "Content-Length": str(len(body))})
            r = conn.getresponse()
            data = r.read()
            cookies = r.headers.get_all("Set-Cookie") or []
            conn.close()
        except (OSError, http.client.HTTPException) as e:
            raise Unreachable(UNREACHABLE) from e
        if r.status in (401, 403):
            raise Refused(REFUSED)
        if r.status != 200:
            raise Unreachable(f"{UNREACHABLE} (login answered {r.status})")
        try:
            tok = json.loads(data or b"{}").get("token")
        except ValueError:
            tok = None
        if not isinstance(tok, str) or not tok:   # a neko with cookies on: the token is its session cookie
            for ck in cookies:
                name, _, rest = ck.partition("=")
                if name.strip() == "NEKO_SESSION" and rest.split(";")[0]:
                    tok = rest.split(";")[0]
        if not isinstance(tok, str) or not tok:
            raise Unreachable(f"{UNREACHABLE} (login gave no session token)")
        return tok

    def token(self, fresh=False):
        with self._lock:
            if fresh or not self._token:
                self._token = self.login()
            return self._token

    def request(self, method, path, body=None, ctype=None):
        """One API call upstream with the Bearer → (status, content type, body bytes). A 401 renews the token and tries once more."""
        tok = self.token()
        for attempt in (0, 1):
            headers = {"Authorization": f"Bearer {tok}"}
            if body is not None:
                headers["Content-Length"] = str(len(body))
                headers["Content-Type"] = ctype or "application/json"
            try:
                conn = self._conn()
                conn.request(method, path, body=body, headers=headers)
                r = conn.getresponse()
                data = r.read()
                conn.close()
            except (OSError, http.client.HTTPException) as e:
                raise Unreachable(UNREACHABLE) from e
            if r.status == 401 and attempt == 0:
                tok = self.token(fresh=True)
                continue
            return r.status, r.headers.get("Content-Type") or "application/json", data
        return 502, "application/json", b""

    def ws_connect(self, key, query=""):
        """Open neko's WebSocket for the page: a TCP socket to the upstream with the upgrade request (the page's own
        Sec-WebSocket-Key, so the 101's accept value fits the page; the token in the query) → (socket, the upstream's answer head
        as bytes, its status, the bytes after the head that are already the page's). A 401 renews the token once."""
        tok = self.token()
        for attempt in (0, 1):
            q = urllib.parse.urlencode({"token": tok}) + (("&" + query) if query else "")
            lines = [f"GET /api/ws?{q} HTTP/1.1", f"Host: {self.host}:{self.port}", "Upgrade: websocket", "Connection: Upgrade",
                     f"Sec-WebSocket-Key: {key}", "Sec-WebSocket-Version: 13"]
            try:
                sock = socket.create_connection((self.host, self.port), timeout=self.timeout)
                if self.tls:
                    sock = ssl.create_default_context().wrap_socket(sock, server_hostname=self.host)
                sock.sendall(("\r\n".join(lines) + "\r\n\r\n").encode())
                head = b""
                while b"\r\n\r\n" not in head:
                    chunk = sock.recv(4096)
                    if not chunk or len(head) > MAX_HEAD:
                        raise OSError("short upgrade answer")
                    head += chunk
            except OSError as e:
                raise Unreachable(UNREACHABLE) from e
            end = head.index(b"\r\n\r\n") + 4
            status_line, extra = head[:end], head[end:]
            parts = status_line.split(b" ", 2)
            status = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else 0
            if status == 401 and attempt == 0:
                sock.close()
                tok = self.token(fresh=True)
                continue
            return sock, status_line, status, extra
        raise Unreachable(UNREACHABLE)


def splice(a, b, idle=None):
    """Bytes both ways between two connected sockets until either side closes (or sends nothing for `idle` seconds)."""
    sel = selectors.DefaultSelector()
    peers = {a: b, b: a}
    for s in peers:
        s.setblocking(False)
        sel.register(s, selectors.EVENT_READ)
    try:
        while len(peers) == 2:
            ready = sel.select(timeout=idle)
            if not ready:
                return
            for key, _ in ready:
                s = key.fileobj
                data = _drain(s)
                if data is None:
                    continue
                if not data:
                    return
                try:
                    _nonblocking_sendall(peers[s], data)
                except OSError:
                    return
    finally:
        for s in list(peers):
            try:
                sel.unregister(s)
            except (KeyError, ValueError):
                pass
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            s.close()


_WAIT = (BlockingIOError, InterruptedError, ssl.SSLWantReadError, ssl.SSLWantWriteError)


def _drain(sock):
    """What a readable socket holds now: bytes; b"" when it closed; None when nothing was there after all. A TLS socket (the
    public listener, design §4) may hold decrypted bytes the selector cannot see (pending()): those are taken too."""
    out = b""
    while True:
        try:
            chunk = sock.recv(65536)
        except _WAIT:
            return out or None
        except OSError:
            return out
        if not chunk:
            return out
        out += chunk
        if not (isinstance(sock, ssl.SSLSocket) and sock.pending()):
            return out


def _nonblocking_sendall(sock, data):
    """sendall on a non-blocking socket (plain or TLS): wait for writability between partial sends. True when done."""
    view = memoryview(data)
    while view:
        try:
            n = sock.send(view)
        except _WAIT:
            selectors_wait(sock)
            continue
        view = view[n:]
    return True


def selectors_wait(sock, timeout=DEFAULT_TIMEOUT):
    sel = selectors.DefaultSelector()
    sel.register(sock, selectors.EVENT_WRITE)
    try:
        if not sel.select(timeout=timeout):
            raise OSError("send stalled")
    finally:
        sel.close()
