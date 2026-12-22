"""The PROXY protocol v1 line in front of a public connection (CFG-1302 S4, design §4 "Where TLS ends": the VPS relays the
encrypted stream by hostname and puts the client address first, with the PROXY protocol, so the Z8 still knows who connected).

The public listener reads exactly one line — `PROXY TCP4|TCP6 <src> <dst> <sport> <dport>\\r\\n`, at most 107 bytes — before
the TLS handshake, byte by byte so nothing of the handshake is swallowed. Anything else closes the connection: an HTTP request,
a TLS ClientHello without the line, a line with a bad address, port or field count. `PROXY UNKNOWN` (the spec's "no address
known") is accepted and gives no address. The VPS's relay is the only thing that may speak to this listener; the line is
information for the log and the session table, never authentication."""
import ipaddress
import time
from dataclasses import dataclass

MAX_LINE = 107   # the specification's longest v1 line (TCP6 with full addresses and ports), CRLF included
FAMILIES = {"TCP4": 4, "TCP6": 6}


@dataclass(frozen=True)
class Peer:
    family: str          # TCP4 | TCP6 | UNKNOWN
    src_ip: str | None
    src_port: int | None
    dst_ip: str | None
    dst_port: int | None

    @property
    def address(self):
        """What the request handler sees as the client address: the real client, or ("unknown", 0)."""
        return (self.src_ip or "unknown", self.src_port or 0)


def _port(text):
    if not text.isdigit() or not text.isascii() or (len(text) > 1 and text[0] == "0") or len(text) > 5 or int(text) > 65535:
        raise ValueError("bad port in the PROXY line")
    return int(text)


def _ip(text, version):
    try:
        ip = ipaddress.ip_address(text)
    except ValueError as e:
        raise ValueError("bad address in the PROXY line") from e
    if ip.version != version:
        raise ValueError("address family and address disagree in the PROXY line")
    return str(ip)


def parse(line):
    """The Peer a v1 line names; ValueError for anything that is not exactly one valid v1 line."""
    if not isinstance(line, (bytes, bytearray)) or not 8 <= len(line) <= MAX_LINE or not line.endswith(b"\r\n") or b"\r" in line[:-2] or b"\n" in line[:-2]:
        raise ValueError("not a PROXY v1 line")
    try:
        parts = line[:-2].decode("ascii").split(" ")
    except UnicodeDecodeError as e:
        raise ValueError("not a PROXY v1 line") from e
    if parts[0] != "PROXY" or len(parts) < 2 or "" in parts:
        raise ValueError("not a PROXY v1 line")
    if parts[1] == "UNKNOWN":
        return Peer("UNKNOWN", None, None, None, None)
    if parts[1] not in FAMILIES or len(parts) != 6:
        raise ValueError("not a PROXY v1 line")
    v = FAMILIES[parts[1]]
    return Peer(parts[1], _ip(parts[2], v), _port(parts[4]), _ip(parts[3], v), _port(parts[5]))


def read_line(sock, deadline=None):
    """The first line of a connection, read one byte at a time up to MAX_LINE so the TLS bytes behind it stay in the socket.
    ValueError when the client closes first or sends MAX_LINE bytes without a line end; the socket's own timeout raises OSError.
    With a `deadline` (time.monotonic()), every read waits at most what is left of it — a client dribbling the line one byte
    at a time is cut at the deadline, not after a full timeout per byte (INF-259 M3); a passed deadline is TimeoutError."""
    buf, step = bytearray(), sock.gettimeout()   # the socket's timeout on entry (HANDSHAKE_TIMEOUT) is one read's longest wait
    while len(buf) < MAX_LINE:
        if deadline is not None:
            left = deadline - time.monotonic()
            if left <= 0:
                raise TimeoutError("the PROXY line's deadline passed")
            sock.settimeout(left if step is None else min(step, left))   # INF-259 M3(a) #6
        b = sock.recv(1)
        if not b:
            raise ValueError("closed before a PROXY line")
        buf += b
        if buf.endswith(b"\r\n"):
            return bytes(buf)
    raise ValueError("no PROXY line within %d bytes" % MAX_LINE)


def read_peer(sock, deadline=None):
    """read_line + parse: the Peer, or ValueError / OSError for the caller to close the connection on."""
    return parse(read_line(sock, deadline))
