"""Tests for aos/msgmail.py — Gmail IMAP read-only reader (CFG-1347 slice 1).

A fake IMAP server speaks enough IMAP4rev1 for imaplib over plain TCP on 127.0.0.1 with an ephemeral port.
The reader is tested against it; no real Gmail is ever contacted."""
import email.utils
import json
import os
import re
import socket
import ssl
import stat
import threading
import time

import pytest

import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))


# ---------------------------------------------------------------------------
# Fake IMAP server
# ---------------------------------------------------------------------------

def _rfc2822_date(ts):
    return email.utils.formatdate(ts, localtime=False, usegmt=True)


def _imap_internal_date(ts):
    t = time.gmtime(ts)
    months = "Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split()
    return f'"{t.tm_mday:02d}-{months[t.tm_mon - 1]}-{t.tm_year} {t.tm_hour:02d}:{t.tm_min:02d}:{t.tm_sec:02d} +0000"'


class FakeMessage:
    def __init__(self, uid, flags, date_ts, from_hdr, to_hdr, subject, body_text,
                 cc="", message_id=None, list_id=None, precedence=None, auto_submitted=None,
                 content_type="text/plain", html_body=None):
        self.uid = uid
        self.flags = flags  # e.g. ("\\Seen",)
        self.date_ts = date_ts
        self.from_hdr = from_hdr
        self.to_hdr = to_hdr
        self.cc = cc
        self.subject = subject
        self.body_text = body_text
        self.html_body = html_body
        self.content_type = content_type
        self.message_id = message_id or f"<msg{uid}@fake.test>"
        self.list_id = list_id
        self.precedence = precedence
        self.auto_submitted = auto_submitted

    def raw_bytes(self):
        """Build a simple RFC 822 message."""
        parts = [
            f"From: {self.from_hdr}",
            f"To: {self.to_hdr}",
            f"Subject: {self.subject}",
            f"Date: {_rfc2822_date(self.date_ts)}",
            f"Message-ID: {self.message_id}",
        ]
        if self.cc:
            parts.append(f"Cc: {self.cc}")
        if self.list_id:
            parts.append(f"List-Id: {self.list_id}")
        if self.precedence:
            parts.append(f"Precedence: {self.precedence}")
        if self.auto_submitted:
            parts.append(f"Auto-Submitted: {self.auto_submitted}")
        if self.html_body and not self.body_text:
            parts.append("MIME-Version: 1.0")
            parts.append("Content-Type: text/html; charset=utf-8")
            parts.append("Content-Transfer-Encoding: quoted-printable")
            parts.append("")
            parts.append(self.html_body)
        elif self.html_body and self.body_text:
            boundary = "BOUNDARY123"
            parts.append("MIME-Version: 1.0")
            parts.append(f"Content-Type: multipart/alternative; boundary=\"{boundary}\"")
            parts.append("")
            parts.append(f"--{boundary}")
            parts.append("Content-Type: text/plain; charset=utf-8")
            parts.append("")
            parts.append(self.body_text)
            parts.append(f"--{boundary}")
            parts.append("Content-Type: text/html; charset=utf-8")
            parts.append("")
            parts.append(self.html_body)
            parts.append(f"--{boundary}--")
        else:
            parts.append("MIME-Version: 1.0")
            parts.append("Content-Type: text/plain; charset=utf-8")
            parts.append("Content-Transfer-Encoding: 7bit")
            parts.append("")
            parts.append(self.body_text or "")
        return "\r\n".join(parts).encode("utf-8")


class FakeIMAPServer:
    """A minimal IMAP4rev1 server for testing: LOGIN, CAPABILITY, EXAMINE, UID SEARCH, UID FETCH, LOGOUT.
    Refuses SELECT, STORE, COPY, MOVE, EXPUNGE, APPEND, DELETE, CREATE."""

    REFUSED = {"SELECT", "STORE", "COPY", "MOVE", "EXPUNGE", "APPEND", "DELETE", "CREATE"}

    def __init__(self, messages=None):
        self.messages = {m.uid: m for m in (messages or [])}
        self._sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._sock.bind(("127.0.0.1", 0))
        self.port = self._sock.getsockname()[1]
        self._sock.listen(5)
        self._running = True
        self._thread = threading.Thread(target=self._accept_loop, daemon=True)
        self._thread.start()

    def _accept_loop(self):
        while self._running:
            try:
                self._sock.settimeout(0.5)
                conn, _ = self._sock.accept()
                threading.Thread(target=self._handle, args=(conn,), daemon=True).start()
            except socket.timeout:
                continue
            except OSError:
                break

    def _handle(self, conn):
        try:
            f = conn.makefile("rb")
            conn.sendall(b"* OK IMAP4rev1 Fake Server ready\r\n")
            logged_in = False
            examined = False
            while True:
                line = f.readline()
                if not line:
                    break
                line = line.decode("utf-8", "replace").strip()
                if not line:
                    continue
                parts = line.split(None, 2)
                if len(parts) < 2:
                    continue
                tag, cmd = parts[0], parts[1].upper()
                rest = parts[2] if len(parts) > 2 else ""

                if cmd in self.REFUSED:
                    conn.sendall(f"{tag} BAD {cmd} refused by test server\r\n".encode())
                    continue

                if cmd == "CAPABILITY":
                    conn.sendall(b"* CAPABILITY IMAP4rev1 AUTH=PLAIN\r\n")
                    conn.sendall(f"{tag} OK CAPABILITY completed\r\n".encode())
                elif cmd == "LOGIN":
                    logged_in = True
                    conn.sendall(f"{tag} OK LOGIN completed\r\n".encode())
                elif cmd == "EXAMINE":
                    examined = True
                    n = len(self.messages)
                    conn.sendall(f"* {n} EXISTS\r\n".encode())
                    conn.sendall(f"* 0 RECENT\r\n".encode())
                    conn.sendall(f"{tag} OK [READ-ONLY] EXAMINE completed\r\n".encode())
                elif cmd == "LIST":
                    conn.sendall(b'* LIST (\\HasNoChildren) "/" "INBOX"\r\n')
                    conn.sendall(f"{tag} OK LIST completed\r\n".encode())
                elif cmd == "UID" and rest:
                    sub_parts = rest.split(None, 1)
                    sub_cmd = sub_parts[0].upper()
                    sub_rest = sub_parts[1] if len(sub_parts) > 1 else ""
                    if sub_cmd in self.REFUSED:
                        conn.sendall(f"{tag} BAD {sub_cmd} refused by test server\r\n".encode())
                    elif sub_cmd == "SEARCH":
                        self._uid_search(conn, tag, sub_rest)
                    elif sub_cmd == "FETCH":
                        self._uid_fetch(conn, tag, sub_rest)
                    else:
                        conn.sendall(f"{tag} BAD unknown UID subcommand\r\n".encode())
                elif cmd == "NOOP":
                    conn.sendall(f"{tag} OK NOOP completed\r\n".encode())
                elif cmd == "LOGOUT":
                    conn.sendall(b"* BYE IMAP4rev1 Server logging out\r\n")
                    conn.sendall(f"{tag} OK LOGOUT completed\r\n".encode())
                    break
                elif cmd == "FETCH":
                    # Non-UID FETCH: check for BODY.PEEK
                    if "BODY.PEEK" in rest.upper() or "FLAGS" in rest.upper() or "INTERNALDATE" in rest.upper():
                        conn.sendall(f"{tag} OK FETCH completed\r\n".encode())
                    else:
                        conn.sendall(f"{tag} BAD FETCH not supported without UID\r\n".encode())
                elif cmd == "SEARCH":
                    # Non-UID SEARCH
                    self._uid_search(conn, tag, rest, use_uid=False)
                else:
                    conn.sendall(f"{tag} BAD unknown command\r\n".encode())
        except Exception:
            pass
        finally:
            conn.close()

    def _uid_search(self, conn, tag, criteria, use_uid=True):
        # Simple: parse SINCE date, return all matching UIDs
        since_match = re.search(r"SINCE\s+(\d{1,2}-\w{3}-\d{4})", criteria, re.I)
        uids = []
        for m in sorted(self.messages.values(), key=lambda x: x.uid):
            if since_match:
                from email.utils import parsedate_to_datetime
                try:
                    since_str = since_match.group(1)
                    # Parse IMAP date like "08-Dec-2026"
                    months = {n: i + 1 for i, n in enumerate("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split())}
                    d, mon, y = since_str.split("-")
                    import calendar
                    since_ts = calendar.timegm(time.strptime(f"{y}-{months[mon]:02d}-{int(d):02d}", "%Y-%m-%d"))
                    if m.date_ts < since_ts:
                        continue
                except Exception:
                    pass
            uids.append(str(m.uid))
        conn.sendall(f"* SEARCH {' '.join(uids)}\r\n".encode())
        conn.sendall(f"{tag} OK SEARCH completed\r\n".encode())

    def _uid_fetch(self, conn, tag, rest):
        # Parse UID set and items
        uid_part, _, items_part = rest.partition(" ")
        uids_requested = self._parse_uid_set(uid_part)
        items_upper = items_part.upper()

        # Refuse non-PEEK BODY fetches
        if re.search(r"BODY\[", items_upper) and "BODY.PEEK[" not in items_upper:
            conn.sendall(f"{tag} BAD non-PEEK BODY fetch refused\r\n".encode())
            return

        for uid in uids_requested:
            m = self.messages.get(uid)
            if m is None:
                continue
            raw = m.raw_bytes()
            resp_parts = []
            resp_parts.append(f"UID {m.uid}")
            if "FLAGS" in items_upper:
                flags_str = " ".join(m.flags) if m.flags else ""
                resp_parts.append(f"FLAGS ({flags_str})")
            if "INTERNALDATE" in items_upper:
                resp_parts.append(f"INTERNALDATE {_imap_internal_date(m.date_ts)}")
            if "RFC822.SIZE" in items_upper:
                resp_parts.append(f"RFC822.SIZE {len(raw)}")

            # Handle BODY.PEEK[HEADER.FIELDS (...)]
            header_match = re.search(r"BODY\.PEEK\[HEADER\.FIELDS\s*\(([^)]*)\)\]", items_part, re.I)
            if header_match:
                requested_fields = set(header_match.group(1).upper().split())
                header_lines = []
                for line in raw.decode("utf-8", "replace").split("\r\n"):
                    if not line or line[0] in (" ", "\t"):
                        if header_lines:
                            header_lines[-1] += "\r\n" + line
                        continue
                    if ":" in line:
                        field_name = line.split(":")[0].upper()
                        if field_name in requested_fields:
                            header_lines.append(line)
                    if line == "":
                        break
                header_data = ("\r\n".join(header_lines) + "\r\n\r\n").encode("utf-8")
                resp_parts.append(f"BODY[HEADER.FIELDS ({header_match.group(1)})] {{{len(header_data)}}}")

            # Handle BODY.PEEK[TEXT]<0.N>
            text_match = re.search(r"BODY\.PEEK\[TEXT\]<0\.(\d+)>", items_part, re.I)
            text_data = None
            if text_match:
                limit = int(text_match.group(1))
                # The text part is everything after the first blank line
                raw_str = raw.decode("utf-8", "replace")
                idx = raw_str.find("\r\n\r\n")
                body_part = raw_str[idx + 4:] if idx >= 0 else ""
                text_data = body_part[:limit].encode("utf-8")
                resp_parts.append(f"BODY[TEXT]<0> {{{len(text_data)}}}")

            meta_line = f"* {uid} FETCH ({' '.join(resp_parts)})"

            if header_match and text_data is not None:
                # Two literals: send meta up to the first literal, then header, then rest
                # imaplib handles this by reading tuples
                conn.sendall(f"{meta_line}\r\n".encode()[:0])  # We need to send it properly for imaplib
                # Actually imaplib expects: b'N (... {size}\r\n' then data then b' ... {size}\r\n' then data then b')\r\n'
                # Let's send it in the format imaplib expects
                parts_before_header = f"* {uid} FETCH ({' '.join(p for p in resp_parts if 'HEADER.FIELDS' not in p and 'BODY[TEXT]' not in p)}"
                header_resp = f"BODY[HEADER.FIELDS ({header_match.group(1)})] {{{len(header_data)}}}"
                text_resp = f"BODY[TEXT]<0> {{{len(text_data)}}}"
                # Format: * uid FETCH (UID N FLAGS (...) INTERNALDATE "..." BODY[HEADER.FIELDS (...)]{size}\r\ndata BODY[TEXT]<0>{size}\r\ndata)\r\n
                line1 = f"* {uid} FETCH ("
                line1 += " ".join(p for p in resp_parts if 'HEADER.FIELDS' not in p and 'BODY[TEXT]' not in p)
                line1 += f" BODY[HEADER.FIELDS ({header_match.group(1)})] {{{len(header_data)}}}"
                conn.sendall((line1 + "\r\n").encode())
                conn.sendall(header_data)
                conn.sendall(f" BODY[TEXT]<0> {{{len(text_data)}}}\r\n".encode())
                conn.sendall(text_data)
                conn.sendall(b")\r\n")
            elif header_match:
                line1 = f"* {uid} FETCH ("
                line1 += " ".join(p for p in resp_parts if 'HEADER.FIELDS' not in p)
                line1 += f" BODY[HEADER.FIELDS ({header_match.group(1)})] {{{len(header_data)}}}"
                conn.sendall((line1 + "\r\n").encode())
                conn.sendall(header_data)
                conn.sendall(b")\r\n")
            else:
                conn.sendall(f"{meta_line})\r\n".encode())

        conn.sendall(f"{tag} OK FETCH completed\r\n".encode())

    def _parse_uid_set(self, s):
        """Parse a UID set like '1,3,5' or '1:5' or '1'."""
        result = []
        for part in s.split(","):
            if ":" in part:
                lo, hi = part.split(":", 1)
                result.extend(range(int(lo), int(hi) + 1))
            else:
                if part.strip().isdigit():
                    result.append(int(part.strip()))
        return result

    def stop(self):
        self._running = False
        self._sock.close()


@pytest.fixture
def fake_imap():
    now = time.time()
    messages = [
        FakeMessage(uid=1, flags=("\\Seen",), date_ts=now - 86400, from_hdr="Alice <alice@example.com>",
                    to_hdr="me@gmail.com", subject="Hello", body_text="Hi there, how are you doing today?"),
        FakeMessage(uid=2, flags=(), date_ts=now - 3600, from_hdr="Bob <bob@example.com>",
                    to_hdr="me@gmail.com", subject="Meeting", body_text="Let's meet tomorrow at 10am."),
        FakeMessage(uid=3, flags=("\\Seen",), date_ts=now - 7200, from_hdr="newsletter@lists.example.com",
                    to_hdr="me@gmail.com", subject="Weekly digest", body_text="This week in tech...",
                    list_id="<weekly.lists.example.com>"),
    ]
    srv = FakeIMAPServer(messages)
    yield srv
    srv.stop()


@pytest.fixture
def creds_file(tmp_path):
    creds = {"user": "test@gmail.com", "app_password": "fake"}
    p = tmp_path / "gmail.json"
    p.write_text(json.dumps(creds))
    os.chmod(str(p), 0o600)
    return str(p)


@pytest.fixture
def loose_creds_file(tmp_path):
    creds = {"user": "test@gmail.com", "app_password": "fake"}
    p = tmp_path / "gmail-loose.json"
    p.write_text(json.dumps(creds))
    os.chmod(str(p), 0o644)
    return str(p)


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------


class TestGuard:
    """The guard wrapper refuses SELECT, STORE, non-PEEK fetches."""

    def test_refuses_select(self):
        from aos.msgmail import SafeIMAP, CommandRefused
        # Create a mock connection object
        guard = SafeIMAP.__new__(SafeIMAP)
        guard._conn = None  # Will never be reached
        with pytest.raises(CommandRefused, match="SELECT"):
            guard.select("INBOX")

    def test_refuses_store(self):
        from aos.msgmail import SafeIMAP, CommandRefused
        guard = SafeIMAP.__new__(SafeIMAP)
        guard._conn = None
        with pytest.raises(CommandRefused, match="STORE"):
            guard.store("1", "+FLAGS", "(\\Deleted)")

    def test_refuses_copy(self):
        from aos.msgmail import SafeIMAP, CommandRefused
        guard = SafeIMAP.__new__(SafeIMAP)
        guard._conn = None
        with pytest.raises(CommandRefused, match="COPY"):
            guard.copy("1", "Trash")

    def test_refuses_move(self):
        from aos.msgmail import SafeIMAP, CommandRefused
        guard = SafeIMAP.__new__(SafeIMAP)
        guard._conn = None
        with pytest.raises(CommandRefused, match="MOVE"):
            guard.move("1", "Trash")

    def test_refuses_expunge(self):
        from aos.msgmail import SafeIMAP, CommandRefused
        guard = SafeIMAP.__new__(SafeIMAP)
        guard._conn = None
        with pytest.raises(CommandRefused, match="EXPUNGE"):
            guard.expunge()

    def test_refuses_append(self):
        from aos.msgmail import SafeIMAP, CommandRefused
        guard = SafeIMAP.__new__(SafeIMAP)
        guard._conn = None
        with pytest.raises(CommandRefused, match="APPEND"):
            guard.append("INBOX", None, None, b"data")

    def test_refuses_delete(self):
        from aos.msgmail import SafeIMAP, CommandRefused
        guard = SafeIMAP.__new__(SafeIMAP)
        guard._conn = None
        with pytest.raises(CommandRefused, match="DELETE"):
            guard.delete("INBOX")

    def test_refuses_create(self):
        from aos.msgmail import SafeIMAP, CommandRefused
        guard = SafeIMAP.__new__(SafeIMAP)
        guard._conn = None
        with pytest.raises(CommandRefused, match="CREATE"):
            guard.create("NewFolder")

    def test_refuses_non_peek_fetch_item(self):
        from aos.msgmail import SafeIMAP, CommandRefused
        guard = SafeIMAP.__new__(SafeIMAP)
        guard._conn = None
        with pytest.raises(CommandRefused, match="BODY\\["):
            guard.uid_fetch("1", "(BODY[TEXT])")

    def test_allows_peek_fetch(self):
        """BODY.PEEK items are allowed (but won't work without a real connection)."""
        from aos.msgmail import SafeIMAP, _validate_fetch_items
        # Should not raise
        _validate_fetch_items("(FLAGS BODY.PEEK[HEADER.FIELDS (FROM)] INTERNALDATE UID)")

    def test_guard_raises_before_socket(self):
        """Refused commands raise WITHOUT reaching the socket — the connection is never used."""
        from aos.msgmail import SafeIMAP, CommandRefused
        guard = SafeIMAP.__new__(SafeIMAP)
        guard._conn = None  # None → would crash if reached
        with pytest.raises(CommandRefused):
            guard.store("1", "+FLAGS", "(\\Seen)")


class TestCredentials:
    """Config file loading and permission checks."""

    def test_loads_valid_config(self, creds_file):
        from aos.msgmail import load_credentials
        creds = load_credentials(creds_file)
        assert creds["user"] == "test@gmail.com"
        assert creds["app_password"] == "fake"

    def test_refuses_loose_permissions(self, loose_creds_file):
        from aos.msgmail import load_credentials
        with pytest.raises(PermissionError, match="0600"):
            load_credentials(loose_creds_file)

    def test_missing_file_returns_none(self, tmp_path):
        from aos.msgmail import load_credentials
        result = load_credentials(str(tmp_path / "nonexistent.json"))
        assert result is None


class TestFakeIMAPServer:
    """The fake server models flags and refuses mutating commands."""

    def test_refuses_select(self, fake_imap):
        import imaplib
        conn = imaplib.IMAP4("127.0.0.1", fake_imap.port)
        conn.login("test@gmail.com", "pass")
        with pytest.raises(imaplib.IMAP4.error, match="SELECT"):
            conn.select("INBOX")
        conn.logout()

    def test_refuses_store(self, fake_imap):
        import imaplib
        conn = imaplib.IMAP4("127.0.0.1", fake_imap.port)
        conn.login("test@gmail.com", "pass")
        conn.select("INBOX", readonly=True)  # EXAMINE
        with pytest.raises(imaplib.IMAP4.error, match="STORE"):
            conn.uid("STORE", "1", "+FLAGS", "(\\Seen)")
        conn.logout()

    def test_flags_unchanged_after_fetch(self, fake_imap):
        """After a full peek-only fetch cycle, the flags on every message are identical to before."""
        import imaplib
        conn = imaplib.IMAP4("127.0.0.1", fake_imap.port)
        conn.login("test@gmail.com", "pass")
        conn.select("INBOX", readonly=True)
        # Fetch all with PEEK
        conn.uid("FETCH", "1:3", "(FLAGS BODY.PEEK[HEADER.FIELDS (FROM SUBJECT)] INTERNALDATE UID)")
        # Check flags are unchanged
        for uid, msg in fake_imap.messages.items():
            if uid == 1:
                assert msg.flags == ("\\Seen",), f"uid {uid} flags changed"
            elif uid == 2:
                assert msg.flags == (), f"uid {uid} flags changed"
            elif uid == 3:
                assert msg.flags == ("\\Seen",), f"uid {uid} flags changed"
        conn.logout()


class TestReader:
    """Full fetch cycle through the reader against the fake server."""

    def test_fetches_messages(self, fake_imap, creds_file):
        from aos.msgmail import GmailReader
        reader = GmailReader(creds_file, host="127.0.0.1", port=fake_imap.port, ssl=False)
        msgs = reader.fetch_since(days=7)
        assert len(msgs) >= 2  # at least the recent ones
        # Check structure
        m = msgs[0]
        assert "subject" in m
        assert "sender_addr" in m
        assert "unread" in m
        assert "flags" in m
        assert "ts" in m

    def test_unread_flag(self, fake_imap, creds_file):
        from aos.msgmail import GmailReader
        reader = GmailReader(creds_file, host="127.0.0.1", port=fake_imap.port, ssl=False)
        msgs = reader.fetch_since(days=7)
        by_uid = {m["uid"]: m for m in msgs}
        assert by_uid[1]["unread"] is False  # has \\Seen
        assert by_uid[2]["unread"] is True   # no \\Seen

    def test_unread_refresh_on_second_fetch(self, fake_imap, creds_file):
        from aos.msgmail import GmailReader
        reader = GmailReader(creds_file, host="127.0.0.1", port=fake_imap.port, ssl=False)
        msgs1 = reader.fetch_since(days=7)
        by_uid1 = {m["uid"]: m for m in msgs1}
        assert by_uid1[2]["unread"] is True
        # Simulate marking as read on the server
        fake_imap.messages[2].flags = ("\\Seen",)
        msgs2 = reader.fetch_since(days=7)
        by_uid2 = {m["uid"]: m for m in msgs2}
        assert by_uid2[2]["unread"] is False

    def test_list_id_detected(self, fake_imap, creds_file):
        from aos.msgmail import GmailReader
        reader = GmailReader(creds_file, host="127.0.0.1", port=fake_imap.port, ssl=False)
        msgs = reader.fetch_since(days=7)
        by_uid = {m["uid"]: m for m in msgs}
        assert by_uid[3]["list_id"] == "<weekly.lists.example.com>"
        assert by_uid[3]["bulk"] is True
        assert by_uid[1]["bulk"] is False


class TestDecoding:
    """RFC 2047 headers, qp/base64 bodies, HTML-only, multipart."""

    def test_rfc2047_subject(self, tmp_path):
        """RFC 2047 encoded subject is decoded."""
        now = time.time()
        msg = FakeMessage(uid=10, flags=(), date_ts=now,
                          from_hdr="=?utf-8?B?QWxpY2UgTcO8bGxlcg==?= <alice@example.com>",
                          to_hdr="me@gmail.com",
                          subject="=?utf-8?Q?Gr=C3=BC=C3=9Fe?=",
                          body_text="Hello")
        srv = FakeIMAPServer([msg])
        creds = {"user": "test@gmail.com", "app_password": "fake"}
        cf = tmp_path / "gmail.json"
        cf.write_text(json.dumps(creds))
        os.chmod(str(cf), 0o600)
        try:
            from aos.msgmail import GmailReader
            reader = GmailReader(str(cf), host="127.0.0.1", port=srv.port, ssl=False)
            msgs = reader.fetch_since(days=1)
            assert len(msgs) == 1
            assert "Grüße" in msgs[0]["subject"]
            assert "Müller" in msgs[0]["sender_name"]
        finally:
            srv.stop()

    def test_html_only_stripped(self, tmp_path):
        """HTML-only mail has tags stripped to text."""
        now = time.time()
        msg = FakeMessage(uid=11, flags=(), date_ts=now,
                          from_hdr="Bob <bob@example.com>",
                          to_hdr="me@gmail.com",
                          subject="HTML only",
                          body_text=None,
                          html_body="<html><body><p>Hello <b>world</b></p></body></html>")
        srv = FakeIMAPServer([msg])
        creds = {"user": "test@gmail.com", "app_password": "fake"}
        cf = tmp_path / "gmail.json"
        cf.write_text(json.dumps(creds))
        os.chmod(str(cf), 0o600)
        try:
            from aos.msgmail import GmailReader
            reader = GmailReader(str(cf), host="127.0.0.1", port=srv.port, ssl=False)
            msgs = reader.fetch_since(days=1)
            assert len(msgs) == 1
            assert "Hello" in msgs[0]["text"]
            assert "<p>" not in msgs[0]["text"]
        finally:
            srv.stop()

    def test_multipart_prefers_plain(self, tmp_path):
        """Multipart/alternative picks text/plain over HTML."""
        now = time.time()
        msg = FakeMessage(uid=12, flags=(), date_ts=now,
                          from_hdr="Carol <carol@example.com>",
                          to_hdr="me@gmail.com",
                          subject="Multipart",
                          body_text="Plain text version",
                          html_body="<html><body><p>HTML version</p></body></html>")
        srv = FakeIMAPServer([msg])
        creds = {"user": "test@gmail.com", "app_password": "fake"}
        cf = tmp_path / "gmail.json"
        cf.write_text(json.dumps(creds))
        os.chmod(str(cf), 0o600)
        try:
            from aos.msgmail import GmailReader
            reader = GmailReader(str(cf), host="127.0.0.1", port=srv.port, ssl=False)
            msgs = reader.fetch_since(days=1)
            assert len(msgs) == 1
            assert "Plain text version" in msgs[0]["text"]
        finally:
            srv.stop()

    def test_preview_truncated(self, tmp_path):
        """Preview is capped at 140 characters."""
        now = time.time()
        long_text = "A" * 300
        msg = FakeMessage(uid=13, flags=(), date_ts=now,
                          from_hdr="Dan <dan@example.com>",
                          to_hdr="me@gmail.com",
                          subject="Long",
                          body_text=long_text)
        srv = FakeIMAPServer([msg])
        creds = {"user": "test@gmail.com", "app_password": "fake"}
        cf = tmp_path / "gmail.json"
        cf.write_text(json.dumps(creds))
        os.chmod(str(cf), 0o600)
        try:
            from aos.msgmail import GmailReader
            reader = GmailReader(str(cf), host="127.0.0.1", port=srv.port, ssl=False)
            msgs = reader.fetch_since(days=1)
            assert len(msgs[0]["preview"]) <= 140
        finally:
            srv.stop()


class TestBulkDetection:
    """Bulk: List-Id, Precedence bulk/list, Auto-Submitted != 'no'."""

    def test_precedence_bulk(self, tmp_path):
        now = time.time()
        msg = FakeMessage(uid=20, flags=(), date_ts=now, from_hdr="news@example.com",
                          to_hdr="me@gmail.com", subject="Newsletter", body_text="Content",
                          precedence="bulk")
        srv = FakeIMAPServer([msg])
        creds = {"user": "test@gmail.com", "app_password": "fake"}
        cf = tmp_path / "gmail.json"
        cf.write_text(json.dumps(creds))
        os.chmod(str(cf), 0o600)
        try:
            from aos.msgmail import GmailReader
            reader = GmailReader(str(cf), host="127.0.0.1", port=srv.port, ssl=False)
            msgs = reader.fetch_since(days=1)
            assert msgs[0]["bulk"] is True
        finally:
            srv.stop()

    def test_precedence_list(self, tmp_path):
        now = time.time()
        msg = FakeMessage(uid=21, flags=(), date_ts=now, from_hdr="list@example.com",
                          to_hdr="me@gmail.com", subject="List mail", body_text="Content",
                          precedence="list")
        srv = FakeIMAPServer([msg])
        creds = {"user": "test@gmail.com", "app_password": "fake"}
        cf = tmp_path / "gmail.json"
        cf.write_text(json.dumps(creds))
        os.chmod(str(cf), 0o600)
        try:
            from aos.msgmail import GmailReader
            reader = GmailReader(str(cf), host="127.0.0.1", port=srv.port, ssl=False)
            msgs = reader.fetch_since(days=1)
            assert msgs[0]["bulk"] is True
        finally:
            srv.stop()

    def test_auto_submitted(self, tmp_path):
        now = time.time()
        msg = FakeMessage(uid=22, flags=(), date_ts=now, from_hdr="bot@example.com",
                          to_hdr="me@gmail.com", subject="Auto", body_text="Content",
                          auto_submitted="auto-generated")
        srv = FakeIMAPServer([msg])
        creds = {"user": "test@gmail.com", "app_password": "fake"}
        cf = tmp_path / "gmail.json"
        cf.write_text(json.dumps(creds))
        os.chmod(str(cf), 0o600)
        try:
            from aos.msgmail import GmailReader
            reader = GmailReader(str(cf), host="127.0.0.1", port=srv.port, ssl=False)
            msgs = reader.fetch_since(days=1)
            assert msgs[0]["bulk"] is True
        finally:
            srv.stop()

    def test_auto_submitted_no_is_not_bulk(self, tmp_path):
        now = time.time()
        msg = FakeMessage(uid=23, flags=(), date_ts=now, from_hdr="human@example.com",
                          to_hdr="me@gmail.com", subject="Normal", body_text="Content",
                          auto_submitted="no")
        srv = FakeIMAPServer([msg])
        creds = {"user": "test@gmail.com", "app_password": "fake"}
        cf = tmp_path / "gmail.json"
        cf.write_text(json.dumps(creds))
        os.chmod(str(cf), 0o600)
        try:
            from aos.msgmail import GmailReader
            reader = GmailReader(str(cf), host="127.0.0.1", port=srv.port, ssl=False)
            msgs = reader.fetch_since(days=1)
            assert msgs[0]["bulk"] is False
        finally:
            srv.stop()
