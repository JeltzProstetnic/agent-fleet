"""The public listener (CFG-1302 S4, design §1 and §4 "Listeners and the loopback rule"): a second loopback listener,
127.0.0.1:8445 by default, where TLS ends (Q-1302-1: the VPS relays the encrypted stream by hostname and never holds a
key) and every connection starts with the relay's PROXY v1 line (aos/proxyproto.py) — then the TLS handshake, then HTTP
through the same Handler as :8431, behind the passkey gate (aos/authroutes.py).

Off unless configured: the certificate, its key and the public origin come together (`--tls-cert --tls-key --public-origin`,
or AOS_TLS_CERT / AOS_TLS_KEY / AOS_PUBLIC_ORIGIN); any one alone is a configuration error, not a half-open listener. The
certificate files are re-read when their mtime changes, so a renewal needs no restart. The PROXY line and the handshake
happen on the connection's own thread, never on the accept loop.

Against a slow or many-handed client (review 2026-12-18 #5): at most MAX_CONNECTIONS connections are handled at once — the
next is closed at the door, before a thread is made for it; and every connection has one deadline, REQUEST_DEADLINE from its
accept, for the PROXY line, the handshake and the request's line and headers together (DeadlineFile is the handler's rfile),
while a body may take BODY_GRACE plus its length at MIN_BODY_RATE. The TLS context (#6) takes no renegotiation and only
forward-secret AEAD suites (ECDHE + AES-GCM or ChaCha20) over TLS 1.2 and 1.3.

The exposure risk check (infrastructure INF-259, 2026-12-21): M5 — a connection whose TCP peer is not TUNNEL_PEER is closed
with nothing said, and the PROXY line is read exactly once; M3 — the deadline bounds every read of the PROXY line and the
whole handshake too, not only the request's headers."""
import os
import socket
import ssl
import sys
import threading
import time
import urllib.parse
from http.server import ThreadingHTTPServer

from aos import proxyproto

DEFAULT_PORT = 8445   # not 8441: that port is taken by another loopback service, a voice relay (CFG-1311 S5); the relay's side stays 172.17.0.1:8441
HANDSHAKE_TIMEOUT = 10    # s: one step of the PROXY line or the TLS handshake (the deadline below bounds them all)
REQUEST_TIMEOUT = 120     # s: one read or write of the request or the answer may wait this long
REQUEST_DEADLINE = 15     # s: from accept to the end of the request's headers — PROXY line, handshake, line and headers
BODY_GRACE = 15           # s: a body may take this long …
MIN_BODY_RATE = 16384     # … plus one second per this many bytes of its Content-Length (a 50 MB upload: ~53 min)
MAX_CONNECTIONS = 32      # connections handled at once; the next is closed at the door, no thread for it
PER_SOURCE = 4            # connections at once per PROXY-line address (INF-259 M3(a) #2); MAX_CONNECTIONS is the backstop
CIPHERS = "ECDHE+AESGCM:ECDHE+CHACHA20"
TUNNEL_PEER = "127.0.0.1"   # the ssh reverse tunnel's local end on the Z8: the only TCP peer whose PROXY line is taken (INF-259 M5)
_JOURNAL_CLEAN = str.maketrans({c: " " for c in map(chr, range(32))} | {"\x7f": " "})


def journal(addr, method, path, status, reason):
    """One line on stderr (the journal under systemd) for the public path (INF-259 M3(a) #4): who, what, the answer and why.
    The path without its query, control characters blanked, each field capped — never a cookie, token or challenge."""
    path = str(path or "-").split("?", 1)[0]
    fields = [str(f if f not in (None, "") else "-").translate(_JOURNAL_CLEAN)[:cap]
              for f, cap in ((addr, 64), (method, 16), (path, 200), (status, 16), (reason, 200))]
    print("afos-public: " + " ".join(fields), file=sys.stderr, flush=True)


def origin_of(text):
    """The public origin, normalised: `https://host[:port]`, lower-cased, without https's default port 443 (a browser's
    Origin header never carries it, so an origin configured with it would match no POST); ValueError for anything else."""
    u = urllib.parse.urlsplit(str(text or "").strip())
    if u.scheme.lower() != "https" or not u.hostname or u.path or u.query or u.fragment or u.username or u.password:
        raise ValueError(f"the public origin must be https://<host>[:port], not {text!r}")
    try:
        port = u.port
    except ValueError as e:
        raise ValueError(f"the public origin has a bad port: {text!r}") from e
    host = f"[{u.hostname}]" if ":" in u.hostname else u.hostname.lower()
    return f"https://{host}" + (f":{port}" if port and port != 443 else "")


def rp_id_of(origin, rp_id=""):
    """The WebAuthn relying party id: the origin's host, or a configured registrable suffix of it (`example.org` for
    `afos.example.org`); anything else is a ValueError."""
    host = urllib.parse.urlsplit(origin).hostname or ""
    rp = (rp_id or "").strip().lower()
    if not rp:
        return host
    if rp == host or host.endswith("." + rp):
        return rp
    raise ValueError(f"the RP ID {rp!r} is not the public host {host!r} or a suffix of it")


def check_config(cfg):
    """True when the public listener is configured, False when it is off (the default); ValueError for a half configuration."""
    given = (bool(cfg.tls_cert), bool(cfg.tls_key), bool(cfg.public_origin))
    if not any(given):
        return False
    if not all(given):
        raise ValueError("the public listener needs --tls-cert, --tls-key and --public-origin together "
                         "(AOS_TLS_CERT, AOS_TLS_KEY, AOS_PUBLIC_ORIGIN); it is off without them")
    rp_id_of(origin_of(cfg.public_origin), cfg.rp_id)
    if cfg.public_port and cfg.public_port == cfg.port:
        raise ValueError(f"the public listener cannot share port {cfg.port} with the plain one")
    for p in (cfg.tls_cert, cfg.tls_key):
        if not os.path.isfile(p):
            raise ValueError(f"TLS file not found: {p}")
    return True


class TlsFiles:
    """The server's TLS context, rebuilt when the certificate or key file changes on disk (certbot's renewal)."""

    def __init__(self, cert, key):
        self.cert, self.key = cert, key
        self._ctx, self._stamp, self._lock = None, None, threading.Lock()
        self._bad = None   # the stamp of a pair that failed to load (logged once)

    def stamp(self):
        return tuple(os.stat(p).st_mtime_ns for p in (self.cert, self.key))

    def context(self):
        with self._lock:
            try:
                st = self.stamp()
            except OSError:
                if self._ctx is None:
                    raise
                return self._ctx   # the files are being replaced: the last good context serves meanwhile
            if self._ctx is None or st != self._stamp:
                ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
                ctx.minimum_version = ssl.TLSVersion.TLSv1_2
                # no TLS 1.3 session tickets: their key lives for the process, so one memory read later would open recorded
                # sessions (the review's suspicion, INF-259 M3(a)) — a phone makes a full handshake each time, which costs nothing
                ctx.options |= ssl.OP_NO_RENEGOTIATION | ssl.OP_NO_COMPRESSION | ssl.OP_NO_TICKET
                ctx.set_ciphers(CIPHERS)   # TLS 1.2 suites; the 1.3 suites are OpenSSL's own AEAD set
                try:
                    ctx.load_cert_chain(self.cert, self.key)
                except (ssl.SSLError, OSError) as e:
                    # a renewal half-written (the new certificate beside the old key): the last good context serves on,
                    # one line says why (INF-259 M3(a) #7); the first start has none and fails as before
                    if self._ctx is None:
                        raise
                    if self._bad != st:
                        self._bad = st
                        journal("-", "-", self.cert, "tls", f"the new certificate or key does not load ({e.__class__.__name__}): keeps the last good TLS context")
                    return self._ctx
                self._ctx, self._stamp, self._bad = ctx, st, None
            return self._ctx


class DeadlineFile:
    """The handler's rfile on the public listener: every read is cut at a deadline — the socket's timeout is set to what is
    left before each recv, so a client that dribbles bytes cannot hold the connection's thread. `readline` (the request
    line and the headers) runs against the connection's deadline; `read(n)` (a body) against BODY_GRACE + n / MIN_BODY_RATE
    of its own. A passed deadline raises TimeoutError, which the handler takes as the request timing out: closed, unanswered."""

    def __init__(self, sock, deadline):
        self.sock, self.deadline, self.buf = sock, deadline, bytearray()

    def _recv(self, n, until):
        left = until - time.monotonic()
        if left <= 0:
            raise TimeoutError("the request's deadline passed")
        self.sock.settimeout(min(left, REQUEST_TIMEOUT))
        return self.sock.recv(n)

    def readline(self, limit=-1):
        while b"\n" not in self.buf and (limit < 0 or len(self.buf) < limit):
            chunk = self._recv(8192, self.deadline)
            if not chunk:
                break
            self.buf += chunk
        i = self.buf.find(b"\n")
        n = i + 1 if i >= 0 else len(self.buf)
        if limit >= 0:
            n = min(n, limit)
        line = bytes(self.buf[:n])
        del self.buf[:n]
        return line

    def read(self, n):
        until = time.monotonic() + BODY_GRACE + n / MIN_BODY_RATE
        while len(self.buf) < n:
            chunk = self._recv(min(65536, n - len(self.buf)), until)
            if not chunk:
                break
            self.buf += chunk
        out = bytes(self.buf[:n])
        del self.buf[:n]
        return out

    def close(self):
        pass


class PublicServer(ThreadingHTTPServer):
    """The TLS listener on loopback: PROXY line, handshake, then the shared Handler with the relay's client address."""
    public = True
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, port, handler, tls, max_connections=None):
        self.tls = tls
        tls.context()   # a bad certificate or key fails the start, not the first connection
        self._slots = threading.BoundedSemaphore(int(max_connections or MAX_CONNECTIONS))
        self._conn = threading.local()   # this connection's deadline, for the handler's rfile (one thread per connection)
        self._sources, self._sources_lock = {}, threading.Lock()   # PROXY address → its connections now (PER_SOURCE)
        super().__init__(("127.0.0.1", int(port)), handler)

    def process_request(self, request, client_address):
        """A slot per connection, taken here on the accept loop: none free, and the connection is closed at once — no
        thread, no PROXY line read, nothing said."""
        if not self._slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self._slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._slots.release()

    def reader(self, sock):
        """The DeadlineFile for the handler on this connection's thread (server.Handler.setup)."""
        return DeadlineFile(sock, self._conn.deadline)

    def _take_source(self, addr):
        """A place for one more connection from this PROXY address (PER_SOURCE at once); False when it has them all."""
        with self._sources_lock:
            if self._sources.get(addr, 0) >= PER_SOURCE:
                return False
            self._sources[addr] = self._sources.get(addr, 0) + 1
            return True

    def _free_source(self, addr):
        with self._sources_lock:
            n = self._sources.get(addr, 0) - 1
            if n > 0:
                self._sources[addr] = n
            else:
                self._sources.pop(addr, None)

    def finish_request(self, request, client_address):
        ssock, source, who = None, None, client_address[0]
        deadline = self._conn.deadline = time.monotonic() + REQUEST_DEADLINE
        try:
            # INF-259 M5: the PROXY line is the tunnel's word, so only the tunnel's local end may say it — anything else on
            # the box (another loopback address) is closed before a byte is read. Exactly one line: what follows is the
            # ClientHello, so a second PROXY line fails the handshake below.
            if client_address[0] != TUNNEL_PEER:
                raise ValueError("not the tunnel's end")
            request.settimeout(HANDSHAKE_TIMEOUT)
            peer = proxyproto.read_peer(request, deadline)
            who = peer.address[0]
            # one source cannot take the 32 slots (INF-259 M3(a) #2): PER_SOURCE per PROXY address, PROXY UNKNOWN one bucket
            if not self._take_source(who):
                raise ValueError(f"more than {PER_SOURCE} connections at once from this address")
            source = who
            left = deadline - time.monotonic()
            if left <= 0:
                raise TimeoutError("the PROXY line took the whole deadline")
            # the whole handshake within what is left of the deadline (CPython's do_handshake keeps one deadline for the
            # socket's timeout): a ClientHello dribbled a byte at a time is cut there (INF-259 M3)
            request.settimeout(min(HANDSHAKE_TIMEOUT, left))
            ssock = self.tls.context().wrap_socket(request, server_side=True)
            ssock.settimeout(REQUEST_TIMEOUT)
            self.RequestHandlerClass(ssock, peer.address, self)
        except (ValueError, OSError, ssl.SSLError) as e:
            # garbage instead of a PROXY line, a failed handshake, a dropped connection, a deadline: closed, nothing said —
            # one journal line (INF-259 M3(a) #4)
            journal(who, "-", "-", "closed", f"{e.__class__.__name__}: {e}")
        except Exception as e:   # a handler's own failure: its line, then the traceback as before
            journal(who, "-", "-", "error", f"handler error: {e.__class__.__name__}")
            raise
        finally:
            if source is not None:
                self._free_source(source)
            if ssock is not None:
                try:
                    ssock.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                ssock.close()
