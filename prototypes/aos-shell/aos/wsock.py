"""A WebSocket on the standard library, enough for the hands (CFG-1328): the server side upgrades a BaseHTTPRequestHandler's
connection (RFC 6455: accept key, masked client frames, fragments, ping/pong, close), the client side is for the tests'
fake extension. Text messages only. Limits (review 2026-12-07, finding 5): a message over MAX_PAYLOAD or in more than
FRAGMENTS_MAX fragments closes the socket (1009), the total is a running sum; a server-side socket refuses unmasked frames,
a continuation with no message open and a new text frame while one is open (1002)."""
import base64
import hashlib
import json
import os
import socket
import struct
import threading

GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
MAX_PAYLOAD = 4 * 1024 * 1024
FRAGMENTS_MAX = 1024
TEXT, BINARY, CLOSE, PING, PONG, CONT = 1, 2, 8, 9, 10, 0


class Closed(Exception):
    """The other side closed (or the socket died): .code is the close code (1006 when none was sent)."""

    def __init__(self, code=1006, reason=""):
        super().__init__(f"websocket closed ({code}) {reason}".strip())
        self.code, self.reason = code, reason


class HandshakeFailed(Exception):
    def __init__(self, status, text=""):
        super().__init__(f"websocket handshake failed: {status} {text}".strip())
        self.status = status


def accept_key(key):
    return base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()


def build_frame(opcode, payload, mask=False, fin=True):
    head = bytes([(0x80 if fin else 0) | opcode])
    n = len(payload)
    m = 0x80 if mask else 0
    if n < 126:
        head += bytes([m | n])
    elif n < 65536:
        head += bytes([m | 126]) + struct.pack(">H", n)
    else:
        head += bytes([m | 127]) + struct.pack(">Q", n)
    if not mask:
        return head + payload
    key = os.urandom(4)
    return head + key + bytes(b ^ key[i % 4] for i, b in enumerate(payload))


def parse_frame(data):
    """(fin, opcode, payload, bytes consumed) of one complete frame in data; ValueError when incomplete or too long."""
    if len(data) < 2:
        raise ValueError("short")
    fin, opcode, masked, n, pos = bool(data[0] & 0x80), data[0] & 0x0F, bool(data[1] & 0x80), data[1] & 0x7F, 2
    if n == 126:
        n, pos = struct.unpack(">H", data[2:4])[0], 4
    elif n == 127:
        n, pos = struct.unpack(">Q", data[2:10])[0], 10
    if n > MAX_PAYLOAD:
        raise ValueError("too long")
    key = data[pos:pos + 4] if masked else b""
    pos += 4 if masked else 0
    if len(data) < pos + n:
        raise ValueError("short")
    payload = data[pos:pos + n]
    if masked:
        payload = bytes(b ^ key[i % 4] for i, b in enumerate(payload))
    return fin, opcode, payload, pos + n


def _exact(rfile, n):
    buf = b""
    while len(buf) < n:
        chunk = rfile.read(n - len(buf))
        if not chunk:
            raise Closed()
        buf += chunk
    return buf


def read_frame(rfile):
    """One frame from a buffered reader, blocking: (fin, opcode, payload, masked)."""
    head = _exact(rfile, 2)
    n = head[1] & 0x7F
    more = _exact(rfile, 2 if n == 126 else 8 if n == 127 else 0)
    n = struct.unpack(">H", more)[0] if n == 126 else struct.unpack(">Q", more)[0] if n == 127 else n
    if n > MAX_PAYLOAD:
        raise Closed(1009, "message too big")
    masked = bool(head[1] & 0x80)
    key = _exact(rfile, 4) if masked else b""
    payload = _exact(rfile, n)
    if key:
        payload = bytes(b ^ key[i % 4] for i, b in enumerate(payload))
    return bool(head[0] & 0x80), head[0] & 0x0F, payload, masked


class WebSocket:
    def __init__(self, sock, rfile, mask=False, require_mask=False):
        self.sock, self.rfile, self.mask, self.require_mask = sock, rfile, mask, require_mask
        self._lock, self.closed = threading.Lock(), False

    def _send(self, opcode, payload):
        with self._lock:
            if self.closed:
                raise Closed()
            try:
                self.sock.sendall(build_frame(opcode, payload, mask=self.mask))
            except OSError:
                self.closed = True
                raise Closed() from None

    def send_text(self, text):
        self._send(TEXT, text.encode("utf-8"))

    def send_json(self, obj):
        self.send_text(json.dumps(obj))

    def close(self, code=1000, reason=""):
        try:
            self._send(CLOSE, struct.pack(">H", code) + reason.encode("utf-8")[:120])
        except Closed:
            pass
        self.closed = True
        try:
            self.sock.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass

    def _fail(self, code, reason):
        self.close(code, reason)
        raise Closed(code, reason)

    def recv_text(self):
        """The next text message (fragments joined); answers pings; a close frame or a dead socket raises Closed."""
        parts, total, binary = [], 0, False
        while True:
            try:
                fin, opcode, payload, masked = read_frame(self.rfile)
            except (OSError, ValueError):
                self.closed = True
                raise Closed() from None
            if self.require_mask and not masked:
                self._fail(1002, "client frames must be masked")
            if opcode == CLOSE:
                code = struct.unpack(">H", payload[:2])[0] if len(payload) >= 2 else 1005
                self.closed = True
                raise Closed(code, payload[2:].decode("utf-8", "replace"))
            if opcode == PING:
                self._send(PONG, payload)
            elif opcode in (TEXT, BINARY, CONT):
                if (opcode == CONT) == (not parts):   # a continuation needs an open message; a new message needs none open
                    self._fail(1002, "bad fragment sequence")
                if not parts:
                    binary = opcode == BINARY
                parts.append(payload)
                total += len(payload)
                if total > MAX_PAYLOAD or len(parts) > FRAGMENTS_MAX:
                    self._fail(1009, "message too big")
                if fin:
                    if binary:   # binary messages are ignored
                        parts, total = [], 0
                        continue
                    return b"".join(parts).decode("utf-8", "replace")
            # PONG frames are ignored


def accept(handler):
    """Upgrade a BaseHTTPRequestHandler's current request to a WebSocket (writes the 101), or None after a 400."""
    h = handler.headers
    key = h.get("Sec-WebSocket-Key")
    if "websocket" not in (h.get("Upgrade") or "").lower() or "upgrade" not in (h.get("Connection") or "").lower() \
            or not key or h.get("Sec-WebSocket-Version") != "13":
        handler.send_response(400)
        handler.send_header("Content-Length", "0")
        handler.end_headers()
        return None
    handler.send_response(101)
    handler.send_header("Upgrade", "websocket")
    handler.send_header("Connection", "Upgrade")
    handler.send_header("Sec-WebSocket-Accept", accept_key(key))
    handler.end_headers()
    handler.wfile.flush()
    return WebSocket(handler.connection, handler.rfile, require_mask=True)


def connect(host, port, path, origin=None, host_header=None, timeout=10, **_):
    """A client WebSocket (masked frames), for the tests' fake extension; HandshakeFailed carries a refusal's status."""
    sock = socket.create_connection((host, port), timeout=timeout)
    key = base64.b64encode(os.urandom(16)).decode()
    lines = [f"GET {path} HTTP/1.1", f"Host: {host_header or f'{host}:{port}'}", "Upgrade: websocket", "Connection: Upgrade",
             f"Sec-WebSocket-Key: {key}", "Sec-WebSocket-Version: 13"] + ([f"Origin: {origin}"] if origin else [])
    sock.sendall(("\r\n".join(lines) + "\r\n\r\n").encode())
    rfile = sock.makefile("rb")
    status = rfile.readline().decode("latin-1").split(" ", 2)
    headers = {}
    while True:
        line = rfile.readline()
        if line in (b"\r\n", b"\n", b""):
            break
        k, _, v = line.decode("latin-1").partition(":")
        headers[k.strip().lower()] = v.strip()
    if len(status) < 2 or status[1] != "101":
        sock.close()
        raise HandshakeFailed(int(status[1]) if len(status) > 1 and status[1].isdigit() else 0)
    if headers.get("sec-websocket-accept") != accept_key(key):
        sock.close()
        raise HandshakeFailed(101, "bad accept key")
    return WebSocket(sock, rfile, mask=True)
