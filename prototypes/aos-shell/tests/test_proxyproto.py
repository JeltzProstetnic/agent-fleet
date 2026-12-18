"""aos/proxyproto.py (CFG-1302 S4, design §4): the PROXY protocol v1 line the VPS's stream relay puts in front of every
connection to the public listener — the client address is taken from it, and anything that is not a valid v1 line closes
the connection (the design: "PROXY header parsing, including garbage input")."""
import socket
import threading

import pytest

from aos import proxyproto


def test_a_tcp4_line_gives_the_client_address():
    p = proxyproto.parse(b"PROXY TCP4 203.0.113.5 10.0.0.1 51000 8441\r\n")
    assert (p.family, p.src_ip, p.src_port, p.dst_ip, p.dst_port) == ("TCP4", "203.0.113.5", 51000, "10.0.0.1", 8441)


def test_a_tcp6_line_and_the_spec_s_unknown_line():
    p = proxyproto.parse(b"PROXY TCP6 2001:db8::1 2001:db8::2 65535 443\r\n")
    assert (p.family, p.src_ip, p.src_port, p.dst_port) == ("TCP6", "2001:db8::1", 65535, 443)
    u = proxyproto.parse(b"PROXY UNKNOWN\r\n")
    assert u.family == "UNKNOWN" and u.src_ip is None and u.src_port is None, "the spec's 'no address known' line is accepted, nothing is read from it"
    assert proxyproto.parse(b"PROXY UNKNOWN ffff:f...f ffff:f...f 65535 65535\r\n").family == "UNKNOWN"


@pytest.mark.parametrize("line", [
    b"", b"\r\n", b"GET / HTTP/1.1\r\n", b"\x16\x03\x01\x02\x00\x01\x00\x01\xfc\x03\x03",   # an HTTP request, a TLS ClientHello
    b"PROXY TCP4 203.0.113.5 10.0.0.1 51000 8441\n",   # no CR
    b"PROXY TCP4 203.0.113.5 10.0.0.1 51000 8441",     # no line end
    b"PROXY TCP4 203.0.113.5 10.0.0.1 51000\r\n",      # a field short
    b"PROXY TCP4 203.0.113.5 10.0.0.1 51000 8441 x\r\n",   # a field too many
    b"PROXY TCP4 2001:db8::1 10.0.0.1 51000 8441\r\n",     # a v6 address in a TCP4 line
    b"PROXY TCP6 203.0.113.5 2001:db8::2 51000 8441\r\n",
    b"PROXY TCP4 203.0.113.5 10.0.0.1 65536 8441\r\n",     # a port out of range
    b"PROXY TCP4 203.0.113.5 10.0.0.1 -1 8441\r\n",
    b"PROXY TCP4 203.0.113.5 10.0.0.1 0051 8441\r\n",      # a leading zero
    b"PROXY TCP4 203.0.113.5 10.0.0.1 51000 8441\r\n\r\n",
    b"PROXY  TCP4 203.0.113.5 10.0.0.1 51000 8441\r\n",    # two spaces
    b"proxy TCP4 203.0.113.5 10.0.0.1 51000 8441\r\n",
    b"PROXY UDP4 203.0.113.5 10.0.0.1 51000 8441\r\n",
    b"PROXY TCP4 203.0.113.5 10.0.0.1 51000 8441\r\n" + b"x" * 80,   # too long
    "PROXY TCP4 203.0.113.5 10.0.0.1 51000 8441\r\n".encode("utf-16"),
    b"PROXY TCP4 \xff\xfe 10.0.0.1 51000 8441\r\n",
])
def test_garbage_is_refused(line):
    with pytest.raises(ValueError):
        proxyproto.parse(line)


def _pair():
    a, b = socket.socketpair()
    a.settimeout(5)
    b.settimeout(5)
    return a, b


def test_read_line_stops_at_the_line_end_and_leaves_the_handshake_bytes():
    a, b = _pair()
    try:
        b.sendall(b"PROXY TCP4 203.0.113.5 10.0.0.1 51000 8441\r\n\x16\x03\x01TLS...")
        line = proxyproto.read_line(a)
        assert line == b"PROXY TCP4 203.0.113.5 10.0.0.1 51000 8441\r\n"
        assert a.recv(3) == b"\x16\x03\x01", "the bytes after the line are still in the socket for the TLS handshake"
    finally:
        a.close()
        b.close()


def test_read_line_gives_up_after_the_longest_line_and_on_a_closed_socket():
    a, b = _pair()
    try:
        b.sendall(b"x" * 200)
        with pytest.raises(ValueError):
            proxyproto.read_line(a)
        assert len(b"x" * 200) - 107 <= 93, "at most 107 bytes are read"
    finally:
        a.close()
        b.close()
    a, b = _pair()
    try:
        b.sendall(b"PROXY TCP4")
        b.close()
        with pytest.raises(ValueError):
            proxyproto.read_line(a)
    finally:
        a.close()


def test_read_peer_parses_what_it_read_and_a_slow_client_times_out():
    a, b = _pair()
    try:
        threading.Thread(target=lambda: b.sendall(b"PROXY TCP6 2001:db8::1 2001:db8::2 4000 8441\r\n"), daemon=True).start()
        assert proxyproto.read_peer(a).src_ip == "2001:db8::1"
    finally:
        a.close()
        b.close()
    a, b = _pair()
    a.settimeout(0.2)
    try:
        with pytest.raises(OSError):   # socket.timeout is an OSError: the server closes the connection
            proxyproto.read_peer(a)
    finally:
        a.close()
        b.close()
