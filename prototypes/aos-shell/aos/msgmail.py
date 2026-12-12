"""Gmail IMAP read-only reader (CFG-1347 slice 1).

EXAMINE + BODY.PEEK only: this module can NEVER change anything on the server. The guard wrapper
(SafeIMAP) refuses SELECT, STORE, COPY, MOVE, EXPUNGE, APPEND, DELETE, CREATE and any FETCH item
that is not BODY.PEEK / FLAGS / INTERNALDATE / UID / RFC822.SIZE. Modelled on infrastructure's
hostinger_mail.py read-only guard.

Credentials: ~/.config/afos-mail/gmail.json ({"user": ..., "app_password": ...}), mode 0600.
A missing file means "not configured" (the API says so, no error)."""
import calendar
import email
import email.header
import email.utils
import imaplib
import json
import os
import re
import stat
import time
from html.parser import HTMLParser

DEFAULT_CREDS_PATH = os.path.join(os.path.expanduser("~"), ".config", "afos-mail", "gmail.json")
GMAIL_HOST = "imap.gmail.com"
GMAIL_PORT = 993
PREVIEW_LEN = 140
TEXT_LIMIT = 65536
MONTHS = "Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split()

# Allowed FETCH items — everything else is refused before it reaches the socket.
_SAFE_FETCH = re.compile(r"BODY\.PEEK\[[^\]]*\](?:<\d+\.\d+>)?|RFC822\.SIZE|INTERNALDATE|FLAGS|UID", re.I)


class CommandRefused(RuntimeError):
    """Raised when a mutating IMAP command is attempted."""


def _validate_fetch_items(items):
    """Raise CommandRefused if items contains anything that could set \\Seen or mutate the mailbox."""
    cleaned = _SAFE_FETCH.sub("", items.upper())
    cleaned = re.sub(r"[()\s]", "", cleaned)
    if cleaned:
        raise CommandRefused(f"refusing FETCH with unsafe items: {items} (residual: {cleaned})")


class SafeIMAP:
    """A wrapper around imaplib.IMAP4/IMAP4_SSL that refuses mutating commands before they reach the socket."""

    _REFUSED = {"SELECT", "STORE", "COPY", "MOVE", "EXPUNGE", "APPEND", "DELETE", "CREATE", "RENAME", "SUBSCRIBE"}

    def __init__(self, conn):
        self._conn = conn

    # --- refused commands: raise before touching the socket ---
    def select(self, *a, **kw):
        raise CommandRefused("SELECT refused: use EXAMINE (readonly) only")

    def store(self, *a, **kw):
        raise CommandRefused("STORE refused: read-only connection")

    def copy(self, *a, **kw):
        raise CommandRefused("COPY refused: read-only connection")

    def move(self, *a, **kw):
        raise CommandRefused("MOVE refused: read-only connection")

    def expunge(self, *a, **kw):
        raise CommandRefused("EXPUNGE refused: read-only connection")

    def append(self, *a, **kw):
        raise CommandRefused("APPEND refused: read-only connection")

    def delete(self, *a, **kw):
        raise CommandRefused("DELETE refused: read-only connection")

    def create(self, *a, **kw):
        raise CommandRefused("CREATE refused: read-only connection")

    # --- allowed commands: delegated to the real connection ---
    def login(self, user, password):
        return self._conn.login(user, password)

    def examine(self, folder):
        return self._conn.select(folder, readonly=True)

    def uid_search(self, *criteria):
        return self._conn.uid("SEARCH", *criteria)

    def uid_fetch(self, uids, items):
        _validate_fetch_items(items)
        return self._conn.uid("FETCH", uids, items)

    def capability(self):
        return self._conn.capability()

    def noop(self):
        return self._conn.noop()

    def logout(self):
        try:
            return self._conn.logout()
        except (imaplib.IMAP4.error, OSError):
            pass

    def list(self):
        return self._conn.list()


# --- credentials ---

def load_credentials(path=None):
    """Load gmail.json; return None if missing, raise PermissionError if mode > 0600."""
    p = path or DEFAULT_CREDS_PATH
    if not os.path.isfile(p):
        return None
    mode = os.stat(p).st_mode & 0o777
    if mode & 0o077:
        raise PermissionError(f"refusing {p}: group/other have access (mode {mode:o}); need 0600")
    with open(p, encoding="utf-8") as fh:
        return json.load(fh)


# --- HTML stripping ---

class _HTMLText(HTMLParser):
    BLOCK = {"br", "p", "div", "tr", "li", "table", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "hr"}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.out, self.skip = [], 0

    def handle_starttag(self, tag, attrs):
        self.skip += tag in ("script", "style")
        self.out.append("\n" if tag in self.BLOCK else "")

    def handle_endtag(self, tag):
        self.skip = max(0, self.skip - (tag in ("script", "style")))
        self.out.append("\n" if tag in self.BLOCK else "")

    def handle_data(self, data):
        if not self.skip:
            self.out.append(data)


def html_to_text(html):
    p = _HTMLText()
    p.feed(html)
    p.close()
    lines = [" ".join(line.split()) for line in "".join(p.out).splitlines()]
    return re.sub(r"\n{3,}", "\n\n", "\n".join(lines)).strip()


# --- header decoding ---

def _decode_header(raw):
    """Decode an RFC 2047 header value to a str."""
    if not raw:
        return ""
    try:
        return str(email.header.make_header(email.header.decode_header(raw)))
    except Exception:
        return raw


def _parse_from(raw):
    """Return (display name, email address) from a From header."""
    decoded = _decode_header(raw)
    name, addr = email.utils.parseaddr(decoded)
    return name or addr.split("@")[0], addr.lower()


# --- message parsing ---

def _body_text(msg):
    """text/plain if available, else HTML stripped; from an email.message.Message."""
    if msg.is_multipart():
        plain = html = None
        for part in msg.walk():
            ct = part.get_content_type()
            disp = str(part.get("Content-Disposition") or "")
            if "attachment" in disp:
                continue
            if ct == "text/plain" and plain is None:
                try:
                    plain = part.get_payload(decode=True).decode(part.get_content_charset() or "utf-8", "replace")
                except Exception:
                    plain = str(part.get_payload(decode=True) or b"", "utf-8", "replace")
            elif ct == "text/html" and html is None:
                try:
                    html = part.get_payload(decode=True).decode(part.get_content_charset() or "utf-8", "replace")
                except Exception:
                    html = str(part.get_payload(decode=True) or b"", "utf-8", "replace")
        if plain:
            return plain
        if html:
            return html_to_text(html)
        return ""
    ct = msg.get_content_type()
    try:
        payload = msg.get_payload(decode=True)
        text = payload.decode(msg.get_content_charset() or "utf-8", "replace") if payload else ""
    except Exception:
        text = str(msg.get_payload(decode=True) or b"", "utf-8", "replace")
    if ct == "text/html":
        return html_to_text(text)
    return text


def _is_bulk(list_id, precedence, auto_submitted):
    """True if the mail is bulk / automated."""
    if list_id:
        return True
    if precedence and precedence.lower() in ("bulk", "list"):
        return True
    if auto_submitted and auto_submitted.lower() not in ("no", ""):
        return True
    return False


# --- IMAP reader ---

class GmailReader:
    """Read-only Gmail IMAP reader. Credentials from a 0600 JSON file; test overrides for host/port/ssl."""

    def __init__(self, creds_path=None, host=None, port=None, ssl=True):
        self.creds_path = creds_path or DEFAULT_CREDS_PATH
        self.host = host or GMAIL_HOST
        self.port = port or GMAIL_PORT
        self.ssl = ssl

    @staticmethod
    def _parse_multipart_body(raw_text):
        """Parse a multipart body text, extract text/plain or strip HTML."""
        # Find boundary from the first line
        lines = raw_text.split("\n")
        boundary = None
        for line in lines:
            stripped = line.strip()
            if stripped.startswith("--") and len(stripped) > 2:
                boundary = stripped[2:]
                if boundary.endswith("--"):
                    boundary = boundary[:-2]
                break
        if not boundary:
            return raw_text
        # Split by boundary
        parts = raw_text.split("--" + boundary)
        plain_text = None
        html_text = None
        for part in parts[1:]:  # skip preamble
            if part.strip() == "--" or part.strip() == "":
                continue
            # Split headers from body
            idx = part.find("\n\n")
            if idx < 0:
                idx = part.find("\r\n\r\n")
            if idx < 0:
                continue
            hdrs = part[:idx].lower()
            body = part[idx:].strip()
            if "text/plain" in hdrs:
                plain_text = body
            elif "text/html" in hdrs:
                html_text = body
        if plain_text:
            return plain_text
        if html_text:
            return html_to_text(html_text)
        return raw_text

    def _connect(self, creds):
        if self.ssl:
            conn = imaplib.IMAP4_SSL(self.host, self.port, timeout=60)
        else:
            conn = imaplib.IMAP4(self.host, self.port)
        safe = SafeIMAP(conn)
        safe.login(creds["user"], creds["app_password"])
        return safe

    def fetch_since(self, days=7):
        """Fetch messages from INBOX SINCE the given number of days ago. Returns a list of dicts."""
        creds = load_credentials(self.creds_path)
        if creds is None:
            return []
        conn = self._connect(creds)
        try:
            conn.examine("INBOX")
            since = time.gmtime(time.time() - days * 86400)
            since_str = f"{since.tm_mday:02d}-{MONTHS[since.tm_mon - 1]}-{since.tm_year}"
            typ, data = conn.uid_search(f"SINCE {since_str}")
            if typ != "OK":
                return []
            uids = [x.decode() for x in (data[0] or b"").split() if x.strip()]
            if not uids:
                return []
            uid_set = ",".join(uids)
            items = ("(UID FLAGS INTERNALDATE "
                     "BODY.PEEK[HEADER.FIELDS (FROM TO CC SUBJECT DATE MESSAGE-ID LIST-ID PRECEDENCE AUTO-SUBMITTED)] "
                     f"BODY.PEEK[TEXT]<0.{TEXT_LIMIT}>)")
            typ, raw = conn.uid_fetch(uid_set, items)
            if typ != "OK":
                return []
            return self._parse_fetch(raw)
        finally:
            conn.logout()

    def _parse_fetch(self, raw_data):
        """Parse imaplib FETCH response tuples into message dicts.

        imaplib returns a list where:
        - tuple(meta_bytes, literal_bytes) = a FETCH response with a literal
        - bytes = continuation text (e.g. closing paren, or inter-literal metadata)
        A single UID FETCH can produce multiple tuples (one per literal: headers, text body).
        We group them by scanning for the opening '* N FETCH (' in the first tuple's meta."""
        messages = []
        # Group items into per-UID fetch responses
        groups = []  # each group: list of (meta_str, literal_bytes_or_None)
        current = None
        for item in raw_data:
            if isinstance(item, tuple):
                meta = item[0].decode("ascii", "replace") if isinstance(item[0], bytes) else str(item[0])
                lit = item[1]
                # Does this start a new FETCH response?  "* N FETCH ("
                if re.match(r"\d+\s+\(?\s*\bFETCH\b", meta, re.I) or re.match(r"\*?\s*\d+\s+FETCH", meta, re.I):
                    # Might also look like: '10 (UID 10 ...'
                    pass
                if re.match(r"\d+\s+\(", meta):
                    # New UID response
                    if current is not None:
                        groups.append(current)
                    current = [(meta, lit)]
                elif current is not None:
                    current.append((meta, lit))
                else:
                    current = [(meta, lit)]
            elif isinstance(item, bytes):
                # Closing paren or continuation
                if current is not None:
                    current.append((item.decode("ascii", "replace"), None))
                # else: stray byte, ignore
            # else: ignore

        if current is not None:
            groups.append(current)

        for group in groups:
            msg = self._parse_group(group)
            if msg:
                messages.append(msg)
        return messages

    def _parse_group(self, group):
        """Parse one per-UID group of (meta, literal) pairs into a message dict.

        Gmail returns BODY[TEXT] before BODY[HEADER.FIELDS]; other servers return headers first.
        Each literal is identified by the label at the end of its own meta string, in any order.
        UID/FLAGS/INTERNALDATE are searched across ALL metas of the group."""
        if not group:
            return None

        # Identify header and text literals by label in their own meta, order-independent.
        header_bytes = b""
        text_bytes = b""
        for entry_meta, entry_lit in group:
            if entry_lit is None:
                continue
            upper = (entry_meta or "").upper()
            if "BODY[HEADER" in upper:
                header_bytes = entry_lit
            elif "BODY[TEXT]" in upper:
                text_bytes = entry_lit

        # Combine all meta strings for UID/FLAGS/INTERNALDATE extraction — they may sit on any entry.
        all_meta = " ".join((entry_meta or "") for entry_meta, _ in group)

        # Extract UID
        uid_m = re.search(r"UID\s+(\d+)", all_meta)
        uid = int(uid_m.group(1)) if uid_m else 0

        # Extract FLAGS
        flags_m = re.search(r"FLAGS\s*\(([^)]*)\)", all_meta)
        flags = flags_m.group(1).split() if flags_m else []
        unread = "\\Seen" not in flags

        # Extract INTERNALDATE
        date_m = re.search(r'INTERNALDATE\s+"([^"]*)"', all_meta)
        ts = 0.0
        if date_m:
            try:
                ts = email.utils.mktime_tz(email.utils.parsedate_tz(date_m.group(1)))
            except Exception:
                ts = time.time()

        # Parse headers — unfold RFC 5322 continuation lines (space/tab at start continues previous header)
        from_hdr = ""
        subject = ""
        message_id = ""
        list_id = ""
        precedence = ""
        auto_submitted = ""

        raw_lines = header_bytes.decode("utf-8", "replace").split("\r\n")
        # Unfold: merge continuation lines (starting with space/tab) into the previous line
        unfolded = []
        for line in raw_lines:
            if line and line[0] in (" ", "\t") and unfolded:
                unfolded[-1] += " " + line.strip()
            else:
                unfolded.append(line)

        for line in unfolded:
            if not line:
                continue
            lo = line.lower()
            if lo.startswith("from:"):
                from_hdr = line[5:].strip()
            elif lo.startswith("subject:"):
                subject = line[8:].strip()
            elif lo.startswith("message-id:"):
                message_id = line[11:].strip()
            elif lo.startswith("list-id:"):
                list_id = line[8:].strip()
            elif lo.startswith("precedence:"):
                precedence = line[11:].strip()
            elif lo.startswith("auto-submitted:"):
                auto_submitted = line[15:].strip()

        sender_name, sender_addr = _parse_from(from_hdr)
        subject = _decode_header(subject)

        # Parse the text body from TEXT literal.
        # BODY.PEEK[TEXT] returns the raw body (after the MIME headers) — it may be a single text/plain,
        # or a multipart boundary sequence, or raw HTML.  We try to parse it as a message body.
        body_text = ""
        if text_bytes:
            raw_text = text_bytes.decode("utf-8", "replace")
            # If it looks like a multipart body, wrap it in minimal headers for email.message parsing
            if raw_text.lstrip().startswith("--"):
                # Try to extract the boundary
                body_text = self._parse_multipart_body(raw_text)
            elif "<" in raw_text and ("html" in raw_text.lower() or "<p>" in raw_text.lower() or "<div>" in raw_text.lower()):
                body_text = html_to_text(raw_text)
            else:
                body_text = raw_text

        if not body_text:
            body_text = ""
        bulk = _is_bulk(list_id, precedence, auto_submitted)
        preview = body_text[:PREVIEW_LEN].strip() if body_text else ""

        return {
            "channel": "mail",
            "id": message_id or f"<uid-{uid}@gmail>",
            "uid": uid,
            "ts": ts,
            "sender_name": sender_name,
            "sender_addr": sender_addr,
            "subject": subject,
            "preview": preview,
            "text": body_text,
            "unread": unread,
            "flags": flags,
            "list_id": list_id,
            "precedence": precedence,
            "auto_submitted": auto_submitted,
            "bulk": bulk,
            "person": None,  # filled by messages.py
        }
