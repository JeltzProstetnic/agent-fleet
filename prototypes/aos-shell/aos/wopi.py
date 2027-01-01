"""The WOPI host half of CFG-1507 — office documents in Collabora Online (CODE) inside AFOS. The user 2026-12-13: "lets use collabora
instead (Collabora Online (CODE) is the flagship open-source web version of LibreOffice, distributed as a ready-to-run Docker
container.)"; 2026-12-24: "i'd anyways prefer an embedded libreoffice then at least for that we dont have windows tricks downsides
anymore". Design: docs/design/cfg1507-collabora-in-afos.md. Pure, tested against temp files; server.py serves route() under
/wopi/files/ (C1) and aos/officedocs.py decides which files may be opened here (the allowed roots, the PC's over the hop).

CODE (in its podman container on the Z8) never sees a path: AFOS opens a document here and gets an opaque id and a token for it; the
page loads CODE's editor (its address from GET /hosting/discovery, parse_discovery / action_url / editor_url) in an iframe with
WOPISrc = <AFOS origin>/wopi/files/<id> and the token; CODE then asks AFOS — the WOPI host — three things, which route() answers:
  GET  /wopi/files/<id>            CheckFileInfo: name, size, who, may he write, where the editor may post messages to
  GET  /wopi/files/<id>/contents   GetFile: the bytes
  POST /wopi/files/<id>/contents   PutFile: the new bytes — refused as a CONFLICT (409, {"COOLStatusCode": 1010}) when the
                                   X-COOL-WOPI-Timestamp CODE sends is not the file's LastModifiedTime any more (something else
                                   wrote the file meanwhile: his desktop LibreOffice, a session, a sync); CODE then asks him and
                                   retries WITHOUT the header when he chooses to overwrite. Every overwrite first keeps the bytes
                                   that were there as a version (<versions>/<id>/<stamp>-<name>, KEEP_VERSIONS newest), then
                                   replaces the file atomically under its own name.
The token travels as ?access_token= and as Authorization: Bearer (the SDK sends both); it is bound to ONE file and expires after
TOKEN_TTL_S (access_token_ttl, ms since the epoch, is handed to the page for the form post). A wrong token answers 401 whether the
id exists or not. UserCanNotWriteRelative is true: no Save As into a path the page names (PutRelativeFile is not served). No locks
(SupportsLocks false): one user, one editor per file, the timestamp is the guard. The page-facing view names no path and no token."""
import datetime
import mimetypes
import os
import re
import secrets
import tempfile
import threading
import time
import urllib.parse
import xml.etree.ElementTree as ET

from . import office

MAX_BYTES = 50 * 1024 * 1024      # a document CODE gets or gives (the hop's put cap is the same size)
KEEP_VERSIONS = 20                # per document: the bytes before each of the newest overwrites
TOKEN_TTL_S = 8 * 3600            # a token's life; CODE warns him 15 minutes before it ends (SDK)
CONFLICT = 1010                   # COOLStatusCode: the file changed in storage — CODE asks him, then retries without the stamp
CHAT = "chat"
NO_FILE = "no such file"
NOT_OFFICE = "not an office document"
TOO_LARGE = f"larger than {MAX_BYTES // (1024 * 1024)} MiB: too large for the editor"
EMPTY = "an empty document is never a save"
READ_ONLY = "opened read-only"
_ID = re.compile(r"^[0-9A-Za-z_-]{1,40}$")
_FILES = re.compile(r"^/wopi/files/([0-9A-Za-z_-]{1,40})(/contents)?$")
_PLACEHOLDER = re.compile(r"<[^<>]*>")   # Office Online's optional urlsrc parameters (<ui=UI_LLCC&>); Collabora's urlsrc has none


# ---- the discovery XML → the editor's address ----------------------------------------------------------------------------------
def parse_discovery(text):
    """GET /hosting/discovery → {"ext": {extension: urlsrc}, "mime": {mime type: urlsrc}} for the edit actions, plus "view:" keys
    for view-only ones (a PDF). Not XML, or not WOPI discovery: empty tables, never an error."""
    out = {"ext": {}, "mime": {}}
    try:
        root = ET.fromstring(text or "")
    except ET.ParseError:
        return out
    for app in root.iter("app"):
        name = (app.get("name") or "").strip().lower()
        for act in app.findall("action"):
            src, ext, what = act.get("urlsrc") or "", (act.get("ext") or "").strip().lower(), (act.get("name") or "").strip().lower()
            if not src or what not in ("edit", "view"):
                continue
            key = "" if what == "edit" else "view:"
            if ext:
                out["ext"].setdefault(key + ext, src)
            elif "/" in name:
                out["mime"].setdefault(key + name, src)
    return out


def action_url(disc, name, want="edit"):
    """The urlsrc of the editor for that file name — by its extension, else by its MIME type — or None."""
    if not isinstance(name, str) or not name or not isinstance(disc, dict):
        return None
    ext = os.path.splitext(name)[1].lower().lstrip(".")
    key = "" if want == "edit" else "view:"
    hit = disc.get("ext", {}).get(key + ext) if ext else None
    if hit:
        return hit
    mime = (mimetypes.guess_type(name)[0] or "").lower()
    return disc.get("mime", {}).get(key + mime) if mime else None


def editor_url(urlsrc, wopisrc):
    """The iframe's address: the urlsrc without placeholders, WOPISrc=<the file's WOPI address> appended (the token goes in the
    form post, never in the address)."""
    base = _PLACEHOLDER.sub("", urlsrc or "")
    sep = "" if base.endswith(("?", "&")) else ("&" if "?" in base else "?")
    return f"{base}{sep}WOPISrc={urllib.parse.quote(wopisrc or '', safe='')}"


def stamp(mtime_ns):
    """A file's LastModifiedTime as the SDK shows it: ISO 8601 round-trip, UTC, seven fractional digits (100 ns)."""
    secs, rest = divmod(int(mtime_ns), 1_000_000_000)
    return datetime.datetime.fromtimestamp(secs, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S") + f".{rest // 100:07d}Z"


def _clean(name):
    return re.sub(r"[^\w.()+,@ -]+", "_", name).strip("._ ")[:80] or "document"


# ---- the host ----------------------------------------------------------------------------------------------------------------
class Host:
    def __init__(self, versions, clock=time.time, token=lambda: secrets.token_urlsafe(24), ids=lambda: secrets.token_hex(8),
                 origin="", user=("user", "User"), ttl=TOKEN_TTL_S, post_origin=None):
        """versions: the directory the overwritten bytes go to (under the state dir, never beside his file). origin: AFOS's WOPI
        listener's own loopback origin as CODE reaches it (the WOPISrc host), a string or a callable asked when needed (the port is
        known only once bound). post_origin: the AFOS page's origin — what the editor may postMessage to — CONFIGURED (a string or a
        callable; review 2026-12-31 LOW-8: never taken from an opener's Origin header), else `origin`. user: (id, friendly name) CODE
        shows for him."""
        self.versions, self.clock, self.token, self.ids, self._origin, self.ttl = versions, clock, token, ids, origin, ttl
        self._post_origin = post_origin
        self.user_id, self.user_name = user
        self.docs, self.lock = {}, threading.Lock()   # id → {path, name, place, project, write, tokens: {token: expiry}, sink, remote, pending}

    @property
    def origin(self):
        o = self._origin() if callable(self._origin) else self._origin
        return (o or "").rstrip("/")

    @property
    def post_origin(self):
        o = self._post_origin() if callable(self._post_origin) else self._post_origin
        return (o or "").rstrip("/") or self.origin

    # ---- opening ----
    def open(self, path, place=CHAT, project=None, write=True, sink=None):
        """An office document on disk → (its record for the page, None) or (None, why). The same path opened again is the same
        record with one more token (a second tab); the view names no path. sink: for a document that lives elsewhere (the PC):
        called with (bytes, checked) before every save; None lets the save go on, an answer (status, body, type) replaces it."""
        if not isinstance(path, str) or not os.path.isabs(path) or not os.path.isfile(path):
            return None, NO_FILE
        if not office.is_office(path):
            return None, NOT_OFFICE
        try:
            if os.path.getsize(path) > MAX_BYTES:
                return None, TOO_LARGE
        except OSError:
            return None, NO_FILE
        tok, now = self.token(), self.clock()
        with self.lock:
            fid = next((k for k, d in self.docs.items() if d["path"] == path), None)
            if fid is None:
                fid = self.ids()
                self.docs[fid] = {"path": path, "name": os.path.basename(path), "place": place if isinstance(place, str) and place else CHAT,
                                  "project": project or None, "write": write is True, "tokens": {}, "sink": sink,
                                  "remote": sink is not None, "pending": False}
            d = self.docs[fid]
            d["write"] = d["write"] or write is True
            d["tokens"][tok] = now + self.ttl
            rec = self._view(fid, d)
        return dict(rec, token=tok, ttl=int((now + self.ttl) * 1000), wopisrc=self.wopisrc(fid)), None

    def wopisrc(self, fid):
        return f"{self.origin}/wopi/files/{fid}"

    @staticmethod
    def _view(fid, d):
        return {"id": fid, "name": d["name"], "place": d["place"], "project": d["project"], "write": d["write"],
                "remote": d.get("remote", False), "pending": d.get("pending", False)}

    def view(self):
        with self.lock:
            return [self._view(k, d) for k, d in self.docs.items()]

    def mark(self, fid, **flags):
        """Flags of a record the view shows (remote: it lives on the PC; pending: a save waits to be written back); True when
        there is such a record."""
        with self.lock:
            d = self.docs.get(fid) if isinstance(fid, str) else None
            if d:
                d.update({k: bool(v) for k, v in flags.items() if k in ("remote", "pending")})
            return bool(d)

    def renew(self, fid):
        """CFG-1507 C3: one more token for an open record — a page that reloaded, a token about to expire (App_TokenExpiring) —
        as open() answers it, or None for no such record."""
        tok, now = self.token(), self.clock()
        with self.lock:
            d = self.docs.get(fid) if isinstance(fid, str) else None
            if d is None:
                return None
            d["tokens"][tok] = now + self.ttl
            rec = self._view(fid, d)
        return dict(rec, token=tok, ttl=int((now + self.ttl) * 1000), wopisrc=self.wopisrc(fid))

    def set_place(self, fid, place):
        """The tab's place as the page shows it (the widget chosen for it closed before the page took it, CFG-1474); True when
        there is such a record."""
        if not isinstance(place, str) or not place:
            return False
        with self.lock:
            d = self.docs.get(fid) if isinstance(fid, str) else None
            if d:
                d["place"] = place
            return bool(d)

    def id_of(self, path):
        """The id of the open record of that path, or None."""
        with self.lock:
            return next((k for k, d in self.docs.items() if d["path"] == path), None) if isinstance(path, str) else None

    def record(self, fid):
        """An open record with its path (for AFOS itself — a chat line's context), without its tokens; None for no such record."""
        with self.lock:
            d = self.docs.get(fid) if isinstance(fid, str) else None
            return dict(d, tokens=None, sink=None, id=fid) if d else None

    def close(self, fid):
        """The record and every token of it are gone (the tab closed); True when there was one."""
        with self.lock:
            return self.docs.pop(fid, None) is not None if isinstance(fid, str) else False

    def check(self, fid, token):
        """The record a live token of that file opens, with its path — or None (unknown id, another file's token, expired)."""
        if not isinstance(fid, str) or not isinstance(token, str) or not token:
            return None
        with self.lock:
            d = self.docs.get(fid)
            exp = d["tokens"].get(token) if d else None
            if exp is None or exp < self.clock():
                return None
            return dict(d, tokens=None, id=fid)

    # ---- the WOPI calls ----
    def route(self, method, path, query, headers, body=b""):
        """One WOPI request → (status, body, content type): a dict body is JSON, bytes are the file. query: the parsed query
        string (access_token); headers: as received, names in any case."""
        m = _FILES.match(path or "")
        if not m:
            return 404, {"error": "not found"}, "application/json"
        fid, contents = m.group(1), bool(m.group(2))
        d = self.check(fid, self._token(query, headers))
        if d is None:
            return 401, {"error": "unauthorized"}, "application/json"
        if method == "GET" and not contents:
            return self._info(d)
        if method == "GET":
            return self._get(d)
        if method == "POST" and contents:
            return self._put(d, headers, body)
        return 405, {"error": "method not allowed"}, "application/json"

    @staticmethod
    def _token(query, headers):
        tok = query.get("access_token") if isinstance(query, dict) else None
        if isinstance(tok, list):
            tok = tok[0] if tok else None
        if isinstance(tok, str) and tok:
            return tok
        auth = next((v for k, v in (headers or {}).items() if isinstance(k, str) and k.lower() == "authorization"), "")
        return auth[len("Bearer "):].strip() if isinstance(auth, str) and auth.startswith("Bearer ") else None

    @staticmethod
    def _header(headers, name):
        return next((v for k, v in (headers or {}).items() if isinstance(k, str) and k.lower() == name.lower()), None)

    def _info(self, d):
        try:
            st = os.stat(d["path"])
        except OSError:
            return 404, {"error": NO_FILE}, "application/json"
        return 200, {"BaseFileName": d["name"], "Size": st.st_size, "OwnerId": self.user_id, "UserId": self.user_id,
                     "UserFriendlyName": self.user_name, "UserCanWrite": d["write"], "UserCanNotWriteRelative": True,
                     "PostMessageOrigin": self.post_origin, "SupportsLocks": False, "SupportsRename": False,
                     "DisableAISettings": True,   # CODE 26.04's AI assistant stays off: nothing of a document goes to a provider from here
                     "LastModifiedTime": stamp(st.st_mtime_ns)}, "application/json"

    def _get(self, d):
        try:
            with open(d["path"], "rb") as fh:
                return 200, fh.read(), "application/octet-stream"
        except OSError:
            return 404, {"error": NO_FILE}, "application/json"

    def _put(self, d, headers, body):
        if not d["write"]:
            return 403, {"error": READ_ONLY}, "application/json"
        if not isinstance(body, (bytes, bytearray)) or not body:
            return 400, {"error": EMPTY}, "application/json"
        if len(body) > MAX_BYTES:
            return 413, {"error": TOO_LARGE}, "application/json"
        path = d["path"]
        try:
            st = os.stat(path)
        except OSError:
            return 404, {"error": NO_FILE}, "application/json"
        known = self._header(headers, "X-COOL-WOPI-Timestamp")
        checked = isinstance(known, str) and bool(known.strip())
        if checked and known.strip() != stamp(st.st_mtime_ns):
            return 409, {"COOLStatusCode": CONFLICT, "LastModifiedTime": stamp(st.st_mtime_ns)}, "application/json"
        if d.get("sink") is not None:   # the document lives elsewhere (the PC): written there first, or the save is refused
            r = d["sink"](bytes(body), checked)
            if r is not None:
                return r
        try:
            self._keep(d["id"], d["name"], path)
            fd, tmp = tempfile.mkstemp(prefix=".wopi-", suffix=".tmp", dir=os.path.dirname(path))   # the file's own directory: os.replace stays on one filesystem
            try:
                with os.fdopen(fd, "wb") as fh:
                    fh.write(body)
                os.replace(tmp, path)
            except BaseException:
                try:
                    os.unlink(tmp)
                except OSError:
                    pass
                raise
            st = os.stat(path)
        except OSError as e:
            return 500, {"error": f"not saved: {e.strerror or e}"}, "application/json"
        return 200, {"LastModifiedTime": stamp(st.st_mtime_ns)}, "application/json"

    def _keep(self, fid, name, path):
        """The bytes now in the file → <versions>/<id>/<stamp>-<seq>-<name> (the stamp sorts across restarts, the per-record seq
        keeps two saves in one second apart); the oldest beyond KEEP_VERSIONS go."""
        vdir = os.path.join(self.versions, fid)
        os.makedirs(vdir, mode=0o700, exist_ok=True)
        with self.lock:
            d = self.docs.get(fid)
            seq = (d.get("seq") or 0) + 1 if d else 0
            if d:
                d["seq"] = seq
        label = time.strftime("%Y%m%dT%H%M%S", time.gmtime(self.clock())) + f"-{seq:06d}-" + _clean(name)
        fd, tmp = tempfile.mkstemp(prefix=".keep-", dir=vdir)
        with os.fdopen(fd, "wb") as out, open(path, "rb") as src:
            out.write(src.read())
        os.replace(tmp, os.path.join(vdir, label))
        for old in sorted(os.listdir(vdir))[:-KEEP_VERSIONS]:
            try:
                os.unlink(os.path.join(vdir, old))
            except OSError:
                pass
