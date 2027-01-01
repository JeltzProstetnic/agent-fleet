"""What a session opens for the user lands in AFOS (CFG-1474). The user, 2026-12-12: "aiware uses the browser to preview papers, and
i am sure many other projects and agents will open apps and browsers for stuff occasionally. these should always be opened within
AFOS tabs whenever possible, not as separate browser windows on top." Q-1474-TAB: it lands in "The opening session's tab" — the
chat widget that shows the session that opened it; when that session's chat is open nowhere, the primary (first) chat widget.

The fleet's one route for showing the user a file, open-file.sh, asks AFOS first (POST /api/opens {op: request, path | url, win,
project, words}) and launches the Windows app only when AFOS refuses or does not answer. The server keeps each accepted open
here until a page takes it (POST /api/opens {op: take, id}, on its fleet-state poll, which carries the pending list): a web
page, PDF, image or HTML file becomes a docked website in that place (the page does what "+" › Website does, aos/dock.py) — the
file served by AFOS itself under /open/<id>/<name>, so the docked Chrome window gets an http address and never a file:// one; an
office document is opened at once in the embedded office (aos/officedocs.py, CFG-1507 C3 — the desktop dock aos/office.py is retired
for documents, Q-1507-RETIRE: one the office cannot take is accepted with a `notice` for the page, never refused to open-file.sh,
which would start the PC's LibreOffice) and the page opens its tab there; one open already stays where its tab is. A text file (the Notepad row) is
a scratchpad (CFG-1214, UN-087): kind_of() names it `text`, the server records it in aos/scratchpad.py (the file stays the
persistence layer, read and written by the pad's id — nothing of it is served under /open/) and the page shows it as a
scratchpad tab in the session's chat widget; too large or not UTF-8, it is refused and open-file.sh opens it as before.

A served HTML or SVG file runs in a sandbox (no allow-same-origin): a script in a produced report must not reach AFOS's own
loopback API as AFOS itself."""
import json
import mimetypes
import os
import re
import secrets
import threading
import time
import urllib.parse

from . import office, websites
from .attachments import _inside
from .seeds import save_json

# open-file.sh's table (setup/scripts/open-file.sh): what Chrome shows there is a docked website here; what LibreOffice shows is the
# document dock's; the Notepad row is the scratchpad's (CFG-1214). .csv is a Notepad file there, so it is `text` here too.
WEB_EXT = (".pdf", ".html", ".htm", ".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg")
TEXT_EXT = (".txt", ".md", ".log", ".csv", ".tsv", ".json", ".yml", ".yaml", ".toml", ".ini", ".cfg", ".conf", ".env", ".xml", ".sql",
            ".py", ".sh", ".bash", ".zsh", ".ts", ".js", ".tsx", ".jsx", ".rb", ".go", ".rs", ".c", ".h", ".cpp", ".hpp", ".java", ".php",
            ".pl", ".lua", ".r", ".css", ".scss", ".diff", ".patch", ".tex", ".bib", ".gitignore")
CTYPES = {".pdf": "application/pdf", ".html": "text/html; charset=utf-8", ".htm": "text/html; charset=utf-8", ".png": "image/png",
          ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".gif": "image/gif", ".webp": "image/webp", ".svg": "image/svg+xml"}
SANDBOXED = ("text/html; charset=utf-8", "image/svg+xml")   # documents that can run scripts
SANDBOX_CSP = "sandbox allow-scripts allow-forms allow-popups allow-modals allow-downloads"
KEEP = 50            # opens kept (served on after they were taken: a reload, the PDF viewer's second request)
PAGE_WINDOW = 20     # s since a page last polled: longer, and no page is open — open-file.sh launches the app itself
CHAT = "chat"        # the primary chat widget's place (aos/dock.py CHAT)
NO_PAGE = "no AFOS page is open"
NO_BROWSER = "no paired browser (the AFOS hands extension): no docked website"
NO_OFFICE = "no LibreOffice helper here (the live Windows shell only)"
NO_WIN = "an office document needs its Windows path (win) for LibreOffice"
CANNOT = "AFOS cannot show this kind of file"
_ID = re.compile(r"^[0-9A-Za-z_-]{1,40}$")   # an id as issued (token_hex), or a test's
_CLEAN = re.compile(r"[\x00-\x1f\x7f]")


def kind_of(name):
    """open-file.sh's row for a file name: web (Chrome there, a docked website here), office (the document dock), text (Notepad
    there — a scratchpad here, CFG-1214), or None for what no app of ours shows."""
    if not isinstance(name, str) or not name:
        return None
    ext = os.path.splitext(name)[1].lower()
    if ext in WEB_EXT:
        return "web"
    if ext in TEXT_EXT:
        return "text"
    if office.is_office(name):
        return "office"
    return None


def _tabs(rec, key):
    t = rec.get(key) if isinstance(rec, dict) else None
    return [x for x in t if isinstance(x, str)] if isinstance(t, list) else []


def place_for(project, main, chatws, coordinator=None):
    """Q-1474-TAB: the place of the opening session's tab — the chat widget that SHOWS it (its active tab; the main chat first),
    else the main chat when it holds the tab (the Coordinator's Home is the main chat's while no chat widget holds it), else the first chat widget
    holding it, else the primary chat widget. main: aos/desktops.Desktops.view() (tabs, active_tab); chatws: aos/chatwidgets.of().
    A tab is the project's name exactly: another machine's session is `project@machine`, another tab."""
    if not isinstance(project, str) or not project:
        return CHAT
    widgets = sorted((cid, rec) for cid, rec in (chatws or {}).items() if isinstance(cid, str) and isinstance(rec, dict))
    if isinstance(main, dict) and main.get("active_tab") == project:
        return CHAT
    for cid, rec in widgets:
        if rec.get("active") == project and project in _tabs(rec, "tabs"):
            return cid
    # CFG-1720 (Q-HOME-DRAG "Home moves freely"): Home is the main chat's unless a chat widget holds it
    home_away = project == coordinator and any(project in _tabs(rec, "tabs") for _, rec in widgets)
    if (project == coordinator and not home_away) or project in _tabs(main, "tabs"):
        return CHAT
    for cid, rec in widgets:
        if project in _tabs(rec, "tabs"):
            return cid
    return CHAT


_PANE = re.compile(r"^pane-(\d{1,4})$")


def browser_pane(panes):
    """CFG-1689, the user 2026-12-22: "make sure you atempt to open pdfs and all review content in the central website/bhrowser
    widget. thats the presentation surface of the mixed desktop" (superseding Q-1474-TAB for web content): the browser widget a
    web open lands in — the first of the active desktop's (by number); chat widgets never. The page, which sees their sizes, takes
    the largest (static/dock.js Dock.central). None: no browser widget, today's place."""
    keys = [p for p in panes or [] if isinstance(p, str) and _PANE.match(p)]
    return min(keys, key=lambda p: int(_PANE.match(p).group(1))) if keys else None


def _origin(url):
    """(scheme, host, port) of an http(s) address — the port filled in from the scheme — or None."""
    try:
        u = urllib.parse.urlsplit(url) if isinstance(url, str) and url else None
        return (u.scheme.lower(), (u.hostname or "").lower(), u.port or {"http": 80, "https": 443}.get(u.scheme.lower())) \
            if u and u.scheme.lower() in ("http", "https") and u.hostname else None
    except ValueError:
        return None


def _pane_tabs(wins, panes, desk):
    """(window, its active tab, place) of every docked window living in a browser pane of the active desktop, front ones first."""
    out = []
    for w in wins if isinstance(wins, list) else []:
        home = w.get("home") if isinstance(w, dict) else None
        if not isinstance(home, dict) or home.get("desk") != desk or home.get("place") not in (panes or []) or not isinstance(w.get("id"), int):
            continue
        act = next((t for t in w.get("tabs") or [] if isinstance(t, dict) and t.get("active") and isinstance(t.get("id"), int)), None)
        if act and isinstance(act.get("url"), str) and act["url"]:
            out.append((w, act, home["place"]))
    return sorted(out, key=lambda x: x[0].get("front") is not True)


def pane_for(url, wins, panes, desk):
    """CFG-1563, the owner 2026-12-17: "your renders open in the left tab on top of the console, they should go to the middle
    widget" — the browser pane (a docked-browser widget, never the chat or a chat widget) of the active desktop whose window shows
    that address, else that address's origin (scheme, host, port), in its active tab: {place, win, tab}; None — today's place.
    wins: aos/dock.Dock.view()["windows"]; panes: the desktop's browser panes; desk: the active desktop."""
    want = _origin(url)
    if want is None:
        return None
    cands = _pane_tabs(wins, panes, desk)
    exact = [c for c in cands if c[1]["url"] == urllib.parse.urldefrag(url)[0]]
    same = exact or [c for c in cands if _origin(c[1]["url"]) == want]
    if not same:
        return None
    w, tab, place = same[0]
    return {"place": place, "win": w["id"], "tab": tab["id"]}


def clean(v, n):
    """A string from the caller, control characters out, at most n characters; anything else: ''."""
    return _CLEAN.sub("", v)[:n] if isinstance(v, str) else ""


def check(body):
    """What open-file.sh asked for, validated → ({kind, name, path, url, win, project, words, keep}, None) or (None, why): a web address
    (http(s) with a host), or an absolute path to a regular file (any kind: the server says which it can show)."""
    if not isinstance(body, dict):
        return None, "a path or url, please"
    url, path = body.get("url"), body.get("path")
    out = {"project": clean(body.get("project"), 80), "words": clean(body.get("words"), 500), "win": clean(body.get("win"), 1024) or None,
           "keep": body.get("keep") is True}   # CFG-1214 (Q-1214-SAVE): a text file opened as a LASTING scratchpad — its history is kept
    if isinstance(url, str) and url:
        if not websites.valid_url(url):
            return None, "not an http(s) address"
        return dict(out, kind="web", name=urllib.parse.urlsplit(url).hostname or url, path=None, url=url), None
    if not isinstance(path, str) or not path:
        return None, "a path or url, please"
    if not os.path.isabs(path):
        return None, "an absolute path, please"
    if not os.path.isfile(path):
        return None, "no such file"
    return dict(out, kind=kind_of(path), name=os.path.basename(path), path=path, url=None), None


class Opens:
    """The accepted opens, newest last: pending until a page takes one; a web file's bytes served on by id (KEEP of them)."""

    def __init__(self, clock=time.time, token=lambda: secrets.token_hex(8), local=None, path=None, remote_inbox=None):
        """local: AFOS's own loopback origin ("http://127.0.0.1:<port>"), asked when a file is added (the port is known once bound).
        path (CFG-1689): <state>/opens.json — the served files kept across a restart (a docked PDF tab reloads, the PDF viewer
        asks again, the dock reopens a window's addresses from its home); read back as taken, so nothing pops up again."""
        # remote_inbox (CFG-1750): asked per request, the folder afos-remote.sh's put writes copied-over files to — a page there
        # is served alone, no siblings
        self.clock, self.token, self.keep, self.local, self.path = clock, token, KEEP, local, path
        self.remote_inbox = remote_inbox
        self.items, self.lock = self._load(), threading.Lock()

    def _load(self):
        try:
            with open(self.path, encoding="utf-8") as fh:
                raw = json.load(fh)
        except (TypeError, OSError, ValueError):
            return []
        rows = raw.get("items") if isinstance(raw, dict) else None
        out = []
        for r in rows if isinstance(rows, list) else []:
            if isinstance(r, dict) and isinstance(r.get("id"), str) and _ID.match(r["id"]) and isinstance(r.get("path"), str) \
                    and os.path.isabs(r["path"]) and kind_of(r["path"]) == "web":
                out.append({"id": r["id"], "kind": "web", "name": os.path.basename(r["path"]), "path": r["path"], "taken": True})
        return out[-self.keep:]

    def _save(self):   # under self.lock: the served files only (an address or an office document has nothing to serve)
        if not self.path:
            return
        try:
            save_json(self.path, {"items": [{"id": r["id"], "path": r["path"]} for r in self.items if r.get("path")]})
        except OSError:
            pass   # a full disk costs the restart's reload, never the open itself

    def add(self, kind, name, place, project, path=None, url=None, key=None, words="", win=None, was=None, notice=None):
        """win (CFG-1563): the browser pane's docked window the server already navigated to the address — the page brings it
        forward in that pane and docks nothing. A served file's href is relative (the page puts its own origin before it, which
        the PC's Chrome reaches); CFG-1689 B: zhref is the same file at AFOS's own loopback address, for the Z8 browser — Chromium
        running ON the Z8, where the PC's forward origin (127.0.0.1:8433) does not exist. notice (CFG-1507 C3, Q-1507-RETIRE): an
        office document the embedded office could not take (not running) — the page shows this line in the place, opens nothing."""
        rec = {"id": self.token(), "kind": kind, "name": name, "place": place, "project": project or None, "ts": int(self.clock()),
               "words": words or "", "key": key, "taken": False, **({"win": win} if isinstance(win, int) else {}),
               # CFG-1715: the browser widget the place was until this open made it a chat widget (the page renames its windows' place)
               **({"was": was} if isinstance(was, str) else {}), **({"notice": notice} if isinstance(notice, str) and notice else {})}
        rec["href"] = url if url else (f"/open/{rec['id']}/{urllib.parse.quote(name, safe='')}" if path else None)
        local = self.local() if path and not url and callable(self.local) else None
        if isinstance(local, str) and local:
            rec["zhref"] = local + rec["href"]
        with self.lock:
            self.items.append({**rec, "path": path})
            del self.items[:-self.keep]
            self._save()   # every add: an address or document can push the oldest served file out of the bound
        return self._view(rec)

    @staticmethod
    def _view(r):
        return {k: v for k, v in r.items() if k not in ("path", "taken")}

    def pending(self):
        with self.lock:
            return [self._view(r) for r in self.items if not r["taken"]]

    def take(self, oid):
        """The page claims one (the first page wins): the record, or None when it is taken or unknown."""
        with self.lock:
            r = next((x for x in self.items if x["id"] == oid and not x["taken"]), None)
            if r is None:
                return None
            r["taken"] = True
            return self._view(r)

    def file(self, oid):
        """(path, content type) of a web file AFOS serves under /open/<id>/…, or None."""
        if not isinstance(oid, str) or not _ID.match(oid):
            return None
        with self.lock:
            r = next((x for x in self.items if x["id"] == oid), None)
        if not r or not r.get("path"):
            return None
        return r["path"], CTYPES.get(os.path.splitext(r["path"])[1].lower(), "application/octet-stream")

    def asset(self, oid, sub):
        """CFG-1750: what /open/<id>/<sub> serves — (path, content type); None: nothing there (404); REFUSED (403); TOO_LARGE
        (413). A PDF or an image open is its one file whatever the name (today's behaviour); an HTML page is itself under its own
        name (or none), and any other sub-path is a file of its own directory or below it (sibling())."""
        hit = self.file(oid)
        if hit is None:
            return None
        main, ctype = hit
        if os.path.splitext(main)[1].lower() not in HTML_EXT or sub in ("", os.path.basename(main)):
            return main, ctype
        # a page copied over from another machine (CFG-1648) sits beside files of OTHER opens, and its own siblings never came along
        inbox = self.remote_inbox() if callable(self.remote_inbox) else None
        if isinstance(inbox, str) and inbox and _inside(inbox, main):
            return None
        return sibling(os.path.dirname(main), sub)


# CFG-1750: an opened HTML page's own folder, served read-only under its id so its relative images and stylesheets load
HTML_EXT = (".html", ".htm")
ASSET_MAX_BYTES = 50 * 1024 * 1024   # open-file.sh's copy_over cap and afos-remote.sh's put cap (AR_MAX_PUT): 50 MiB
REFUSED, TOO_LARGE = "refused", "too large"
_CRED_NAME = re.compile(r"(\.(key|pem|p12|pfx|ppk|jks|keystore|kdbx|gpg|asc)$|^id_|credential|secret|passw|^vault|^known_hosts$|"
                     r"^authorized_keys)", re.I)


def _hidden(part):
    """A name never served as an asset: empty, . or .., a dotfile or dot-directory (.git, .env, .ssh, .netrc), credential-looking."""
    return part in ("", ".", "..") or part.startswith(".") or bool(_CRED_NAME.search(part))


def sibling(root, sub):
    """The file `sub` (a /-separated path, already percent-decoded once by the server's router) under the folder root, confined
    to it: control characters, NUL and backslashes refused; every part checked by _hidden() before and after realpath (a link to
    .env inside is refused too); a path whose realpath leaves root refused (attachments._inside, the upload folder's rule); not
    a regular file (missing, a folder — never listed) → None; larger than ASSET_MAX_BYTES → TOO_LARGE."""
    if not isinstance(sub, str) or not sub or "\\" in sub or _CLEAN.search(sub):
        return REFUSED
    parts = sub.split("/")
    if any(_hidden(p) for p in parts):
        return REFUSED
    top = os.path.realpath(root)
    full = os.path.realpath(os.path.join(top, *parts))
    if not _inside(top, full) or any(_hidden(p) for p in os.path.relpath(full, top).split(os.sep)):
        return REFUSED
    if not os.path.isfile(full):
        return None
    if os.path.getsize(full) > ASSET_MAX_BYTES:
        return TOO_LARGE
    ext = os.path.splitext(full)[1].lower()
    return full, CTYPES.get(ext) or mimetypes.guess_type(full)[0] or "application/octet-stream"
