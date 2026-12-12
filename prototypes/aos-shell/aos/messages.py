"""Message store and views (CFG-1347 slice 1).

Normalised record: {channel, id, ts, sender_name, sender_addr, subject, preview, text, unread,
list_id, bulk, person}. sqlite3 at <state>/messages/messages.sqlite, dir 0700, file 0600.
Nothing is ever deleted: the owner wants full history."""
import os
import re
import sqlite3
import stat
import time

from aos import overlay

# The fleet's own bots — their mail goes under "other" automatically.
FLEET_BOTS = frozenset({
    "noreply@agent-fleet.local",   # AFD notification sender
})


def fleet_bots():
    """The fleet's own senders: FLEET_BOTS and the installation's own (its overlay's "fleet_bots", e.g. a persona's)."""
    own = overlay.get("fleet_bots", ())
    return FLEET_BOTS | frozenset(x for x in own if isinstance(x, str)) if isinstance(own, (list, tuple)) else FLEET_BOTS

_SCHEMA = """
CREATE TABLE IF NOT EXISTS messages (
    channel   TEXT NOT NULL,
    id        TEXT NOT NULL,
    ts        REAL NOT NULL,
    sender_name TEXT NOT NULL DEFAULT '',
    sender_addr TEXT NOT NULL DEFAULT '',
    subject   TEXT NOT NULL DEFAULT '',
    preview   TEXT NOT NULL DEFAULT '',
    text      TEXT NOT NULL DEFAULT '',
    unread    INTEGER NOT NULL DEFAULT 1,
    list_id   TEXT NOT NULL DEFAULT '',
    bulk      INTEGER NOT NULL DEFAULT 0,
    person    TEXT DEFAULT NULL,
    PRIMARY KEY (channel, id)
);
CREATE INDEX IF NOT EXISTS idx_messages_ts ON messages (ts DESC);
CREATE INDEX IF NOT EXISTS idx_messages_person ON messages (person, ts DESC);
"""


class MessageStore:
    def __init__(self, state_dir):
        self._dir = os.path.join(state_dir, "messages")
        os.makedirs(self._dir, mode=0o700, exist_ok=True)
        # Tighten mode if it was created with a different umask
        os.chmod(self._dir, 0o700)
        self._db_path = os.path.join(self._dir, "messages.sqlite")
        self._init_db()

    def _init_db(self):
        conn = sqlite3.connect(self._db_path)
        try:
            conn.executescript(_SCHEMA)
            conn.commit()
        finally:
            conn.close()
        os.chmod(self._db_path, 0o600)

    def _connect(self):
        return sqlite3.connect(self._db_path)

    def upsert(self, messages):
        """Insert or update messages. The unread flag is refreshed on every fetch."""
        conn = self._connect()
        try:
            for m in messages:
                conn.execute(
                    "INSERT INTO messages (channel, id, ts, sender_name, sender_addr, subject, preview, text, unread, list_id, bulk, person) "
                    "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) "
                    "ON CONFLICT(channel, id) DO UPDATE SET "
                    "unread=excluded.unread, sender_name=excluded.sender_name, sender_addr=excluded.sender_addr, "
                    "subject=excluded.subject, preview=excluded.preview, text=excluded.text, "
                    "list_id=excluded.list_id, person=excluded.person, bulk=excluded.bulk",
                    (m["channel"], m["id"], m["ts"], m.get("sender_name", ""), m.get("sender_addr", ""),
                     m.get("subject", ""), m.get("preview", ""), m.get("text", ""),
                     1 if m.get("unread") else 0, m.get("list_id", ""), 1 if m.get("bulk") else 0,
                     m.get("person")))
            conn.commit()
        finally:
            conn.close()

    def query_time(self, before=None, limit=50, since_days=None):
        """Newest first. `before` pages further back; `since_days` limits the window."""
        conn = self._connect()
        try:
            conn.row_factory = sqlite3.Row
            clauses, params = [], []
            if before is not None:
                clauses.append("ts < ?")
                params.append(before)
            if since_days is not None:
                clauses.append("ts >= ?")
                params.append(time.time() - since_days * 86400)
            where = ("WHERE " + " AND ".join(clauses)) if clauses else ""
            rows = conn.execute(
                f"SELECT * FROM messages {where} ORDER BY ts DESC LIMIT ?",
                params + [limit]).fetchall()
            return [self._row_to_dict(r) for r in rows]
        finally:
            conn.close()

    def query_person(self, before=None, limit=100, since_days=7):
        """Group by person; groups with unread first, 'other' last. Each group: person, unread_count, messages."""
        conn = self._connect()
        try:
            conn.row_factory = sqlite3.Row
            clauses, params = [], []
            if before is not None:
                clauses.append("ts < ?")
                params.append(before)
            if since_days is not None:
                clauses.append("ts >= ?")
                params.append(time.time() - since_days * 86400)
            where = ("WHERE " + " AND ".join(clauses)) if clauses else ""
            rows = conn.execute(
                f"SELECT * FROM messages {where} ORDER BY ts DESC",
                params).fetchall()
            # Group by person (None / bulk / fleet bots → "other")
            groups = {}
            for r in rows:
                d = self._row_to_dict(r)
                key = "other" if d["other"] else d["person"]
                g = groups.setdefault(key, {"person": key, "unread_count": 0, "messages": [],
                                            "latest_ts": 0})
                g["messages"].append(d)
                if d["unread"]:
                    g["unread_count"] += 1
                g["latest_ts"] = max(g["latest_ts"], d["ts"])

            # Sort: groups with unread first (by latest ts desc), then read (by latest ts desc), "other" last
            other = groups.pop("other", None)
            sorted_groups = sorted(groups.values(), key=lambda g: (-g["unread_count"], -g["latest_ts"]))
            # Within unread: those with unread first
            with_unread = [g for g in sorted_groups if g["unread_count"] > 0]
            without_unread = [g for g in sorted_groups if g["unread_count"] == 0]
            result = with_unread + without_unread
            if other:
                result.append(other)
            # Limit messages per group
            for g in result:
                g["messages"] = g["messages"][:limit]
            return result
        finally:
            conn.close()

    @staticmethod
    def _row_to_dict(r):
        d = {
            "channel": r["channel"], "id": r["id"], "ts": r["ts"],
            "sender_name": r["sender_name"], "sender_addr": r["sender_addr"],
            "subject": r["subject"], "preview": r["preview"], "text": r["text"],
            "unread": bool(r["unread"]), "list_id": r["list_id"],
            "bulk": bool(r["bulk"]), "person": r["person"],
        }
        d["other"] = is_other(d)   # the one rule the UI folds by (Q-1347-4)
        return d


def is_other(d):
    """Noise folded under "other" (Q-1347-4): bulk mail, the fleet's own bots, and senders who are none of his people."""
    return bool(d.get("bulk")) or not d.get("person") or d.get("sender_addr") in fleet_bots()


def match_person(sender_addr, people, addr_map=None):
    """Match a sender email to a person in the people list. Returns person id or None."""
    addr = (sender_addr or "").lower().strip()
    if not addr:
        return None
    # Direct lookup in the address map (pre-built from contacts' emails and channels)
    if addr_map and addr in addr_map:
        return addr_map[addr]
    return None


# CFG-1360: regex for email addresses in free text, excluding those inside URLs
_URL_PREFIX = re.compile(r"https?://\S*$")
_EMAIL_RE = re.compile(r"[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}")


def _is_inside_url(text, match):
    """True when the match sits inside a URL (https://…)."""
    before = text[:match.start()]
    # Walk backwards from the match: if we hit "://" without whitespace, the match is inside a URL
    return bool(_URL_PREFIX.search(before))


def extract_emails(people):
    """Extract email addresses from people rows' text fields and channels (CFG-1360).

    Returns {lowercase_email: person_id}. Addresses inside URLs are excluded."""
    addr_map = {}
    for p in people:
        pid = p.get("id", "")
        # channels.email (the existing mechanism)
        channels = p.get("channels") or {}
        email_ch = channels.get("email")
        if isinstance(email_ch, str) and email_ch:
            addr_map[email_ch.lower()] = pid
        # regex-extract from text (the notes, relationship, role columns that load_people joins)
        text = p.get("text") or ""
        for m in _EMAIL_RE.finditer(text):
            if not _is_inside_url(text, m):
                addr_map[m.group().lower()] = pid
    return addr_map


def build_addr_map(people):
    """Build an email->person-id map from channels.email and text-extracted addresses (CFG-1360)."""
    addr_map = {}
    for p in people:
        channels = p.get("channels") or {}
        # channels.email (the original mechanism)
        email_ch = channels.get("email")
        if isinstance(email_ch, str) and email_ch:
            addr_map[email_ch.lower()] = p["id"]
        # CFG-1360: regex-extract from text fields (notes, relationship, role)
        text = p.get("text") or ""
        for m in _EMAIL_RE.finditer(text):
            if not _is_inside_url(text, m):
                addr_map[m.group().lower()] = p["id"]
    return addr_map
