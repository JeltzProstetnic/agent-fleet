"""Collabora Online (CODE) behind AFOS, same origin, under /office/ (CFG-1507 C1, design §2 "Proxy /office/*"; the owner 2026-12-13:
"lets use collabora instead …"; Q-1507-WHERE: CODE runs on the Z8 beside AFOS, Q-1507-NET: host networking, its listener on the
Z8's loopback only).

The editor the page shows in an iframe comes from CODE (`/office/browser/<hash>/cool.html`), its WebSocket (`/office/cool/<doc>/ws`)
and its few HTTP calls too — all through this relay. Since C3 (review 2026-12-31) the relay lives on AFOS's OFFICE LISTENER
(server.make_office, 127.0.0.1:8435, /office/ and nothing else), so the editor runs in an origin of its own and never the page's;
CODE's frame-ancestors (the host it is reached by, `127.0.0.1:*`) lets the page frame it. HTTP is relayed request by request (the body read
whole, at most MAX_BODY), the WebSocket upgrade is handed upstream with the page's own Sec-WebSocket-Key and the 101 given back as
it came, then bytes both ways until either side closes (aos/browserproxy.splice; CODE's idle sessions may sit for hours).

What travels: the page's Host UNCHANGED (CODE builds its WebSocket address from it; design §2 `server_name` empty), the request's
headers minus the hop-by-hop ones and minus anything of the page's identity (Cookie, Authorization), plus X-Forwarded-For/Proto/Host.
Back: the upstream's headers minus hop-by-hop and Set-Cookie. CODE's admin console and metrics (`/office/cool/adminws`,
`/office/browser/dist/admin/`, `/office/cool/getMetrics`) are never relayed: 404 before the upstream is asked (and the container
runs with the admin console off, tools/office-code.sh). Behind the AFOS session gate: on :8431 the loopback trust, on the public
listener hidden altogether for now (design §5 "two page schemes": phone editing waits).

Discovery (`GET /office/hosting/discovery`, aos/wopi.parse_discovery) is read once an hour; `editor(name, wopisrc)` gives the page
the editor's address RELATIVE to its own origin (the path and query of CODE's urlsrc), so the iframe loads it through this relay."""
import http.client
import socket
import threading
import time
import urllib.parse

from . import wopi
from .browserproxy import MAX_HEAD, Unreachable, splice, url_of  # noqa: F401 — the same primitives as the Z8 browser's stream

ROOT = "/office/"
DEFAULT_TIMEOUT = 30.0
WS_IDLE = 36000              # s a spliced editor socket may sit silent (design §2: the proxy's 36000 s read timeout)
MAX_BODY = 64 * 1024 * 1024  # an HTTP POST through the relay (CODE's insertfile: an image dropped into a document)
DISCOVERY_TTL = 3600
UNCONFIGURED = "no embedded office is configured (AOS_OFFICE_URL)"
UNREACHABLE = "the embedded office (Collabora Online) is not reachable"
ADMIN = ("/office/cool/adminws", "/office/browser/dist/admin/", "/office/cool/getMetrics")   # never relayed
# never forwarded, either way: hop-by-hop headers, the page's identity, the upstream's cookie; Host is forwarded on purpose
DROP = frozenset(("connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailers", "transfer-encoding", "upgrade",
                  "set-cookie", "cookie", "authorization", "content-length", "x-forwarded-for", "x-forwarded-proto", "x-forwarded-host"))


def _admin(path):
    """CODE's admin console and metrics: the fixed doors, and (review 2026-12-31 LOW) any `admin` segment under /office/browser/
    (the console's assets live at /browser/<hash>/admin/… too)."""
    if any(path == a or path.startswith(a if a.endswith("/") else a + "/") for a in ADMIN):
        return True
    return path.startswith("/office/browser/") and "admin" in path.split("/")


def path_ok(path):
    """A RAW request path this relay passes (as the page sent it — CODE's WebSocket path carries the percent-encoded WOPISrc as one
    segment, so it is relayed undecoded): plain, under /office/, no dot segments, no empty segment, never an admin door."""
    if not isinstance(path, str) or not path.startswith(ROOT) or len(path) <= len(ROOT) or "\\" in path:
        return False
    if any(seg in ("", ".", "..") for seg in path[1:].split("/")):
        return False
    return not _admin(path)


def decoded_ok(path):
    """The same path percent-DECODED once (what the server's gate judges): no climb and no admin door hides behind an encoding."""
    return isinstance(path, str) and path.startswith(ROOT) and ".." not in path.split("/") and not _admin(path)


def _upstream_headers(headers, client, upgrade=None):
    """The request headers that go upstream, as (name, value) pairs: the page's minus DROP, the forwarded trio added."""
    out = [(k, v) for k, v in (headers or {}).items() if isinstance(k, str) and k.lower() not in DROP]
    host = next((v for k, v in out if k.lower() == "host"), "")
    out += [("X-Forwarded-For", client or "127.0.0.1"), ("X-Forwarded-Proto", "http"), ("X-Forwarded-Host", host)]
    if upgrade:
        out += [("Connection", "Upgrade"), ("Upgrade", "websocket")]
    return out


class Code:
    def __init__(self, url, timeout=DEFAULT_TIMEOUT, clock=time.time):
        self.url, self.timeout, self.clock = url_of(url), timeout, clock
        u = urllib.parse.urlsplit(self.url) if self.url else None
        self.host = u.hostname if u else ""
        self.port = (u.port or 80) if u else 0
        self._disc, self._disc_at, self._lock = None, 0.0, threading.Lock()

    def configured(self):
        return bool(self.url)

    def request(self, method, path, query, headers, body, client=None):
        """One HTTP request upstream → (status, [(header, value) …], body bytes). Unreachable when CODE does not answer."""
        target = path + (f"?{query}" if query else "")
        hdrs = dict(_upstream_headers(headers, client))
        if body is not None:
            hdrs["Content-Length"] = str(len(body))
        try:
            conn = http.client.HTTPConnection(self.host, self.port, timeout=self.timeout)
            conn.request(method, target, body=body, headers=hdrs)
            r = conn.getresponse()
            data = r.read()
            out = [(k, v) for k, v in r.getheaders() if k.lower() not in DROP]
            conn.close()
        except (OSError, http.client.HTTPException) as e:
            raise Unreachable(UNREACHABLE) from e
        return r.status, out, data

    def ws_connect(self, path, query, headers, client=None):
        """The editor's WebSocket: a TCP socket upstream with the upgrade request (the page's own key, so the 101's accept value fits
        the page) → (socket, the upstream's answer head as bytes, its status, the bytes after the head that are the page's)."""
        target = path + (f"?{query}" if query else "")
        lines = [f"GET {target} HTTP/1.1"] + [f"{k}: {v}" for k, v in _upstream_headers(headers, client, upgrade=True)]
        try:
            sock = socket.create_connection((self.host, self.port), timeout=self.timeout)
            sock.sendall(("\r\n".join(lines) + "\r\n\r\n").encode("latin-1"))
            head = b""
            while b"\r\n\r\n" not in head:
                chunk = sock.recv(4096)
                if not chunk or len(head) > MAX_HEAD:
                    raise OSError("short upgrade answer")
                head += chunk
        except OSError as e:
            raise Unreachable(UNREACHABLE) from e
        end = head.index(b"\r\n\r\n") + 4
        parts = head[:end].split(b" ", 2)
        status = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else 0
        return sock, head[:end], status, head[end:]

    # ---- discovery → the editor's address ----
    def discovery(self):
        """parse_discovery of GET /office/hosting/discovery, kept DISCOVERY_TTL s; None while unconfigured or unreachable."""
        if not self.configured():
            return None
        with self._lock:
            if self._disc is not None and self.clock() - self._disc_at < DISCOVERY_TTL:
                return self._disc
            try:
                st, _, data = self.request("GET", ROOT + "hosting/discovery", "", {"Host": f"{self.host}:{self.port}"}, None)
            except Unreachable:
                return None
            if st != 200:
                return None
            disc = wopi.parse_discovery(data.decode("utf-8", "replace"))
            if not disc["ext"] and not disc["mime"]:
                return None
            self._disc, self._disc_at = disc, self.clock()
            return disc

    def editor(self, name, wopisrc):
        """The iframe's address for that document, relative to the page's own origin (the relay is same-origin), or None: no office,
        no edit action for that name."""
        src = wopi.action_url(self.discovery(), name)
        if not src:
            return None
        u = urllib.parse.urlsplit(wopi.editor_url(src, wopisrc))
        return u.path + (f"?{u.query}" if u.query else "")

    def alive(self):
        """Is CODE answering its discovery now (the view's dot)? Reads the cache when fresh."""
        return self.discovery() is not None
