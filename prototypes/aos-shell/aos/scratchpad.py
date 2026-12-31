"""Scratchpads (CFG-1214, UN-087), slice 1. The user, 2026-12-03, verbatim: "curently when you present markdowns or similar stuff to
me in notepad, that behavior must be implemented differently in the agenticos: it becomes a scratchpad feature, a chat tab on the
same level as session chat, person chat, mixed chat should be scratchpad tabs named like the markdown or txt or whatever text file
is their persistence layer, but live, so that claude code can react live to edits the user makes within the documents".

A text file a session opens for him (open-file.sh → POST /api/opens, aos/opens.py kind `text`) is a record here: the page shows it as
a tab in the chat area — the same row as the session, persona and (one day) person chats, named after the file — editable, and
the FILE is the persistence layer: the tab's text is written back to it, and a save made outside by another program (Notepad, an
editor) reaches the tab through its etag (Q-087-NOTEPAD "Sync yes"). When both sides changed, nothing is overwritten silently: the
save is refused as a conflict with the disk version, and he says merge (slice 2: the opening session's LLM), fork (his text next
to the file as <name>.fork-<n><ext>, itself a scratchpad) or overwrite. The session's own edits are not an outside save: they arrive
as live typing in the pad (slice 2; Q-1214-CONFLICT: "you should type into it not edit it in background"). Every record names the
session that opened it (project, words) — slice 2 hands his edits to that session's LLM; nothing is sent anywhere here.

Versions (Q-1214-SAVE, the user: "afos/agent-fleet creates and tracks autosaves as minor versions, user saves create major versions …
either it was a temporary conversation on text with a session and gets thrashed even after use, or in rare cases when it actually
becomes a lasting document like a system prompt we are editing together … it even keeps its history persisted, minor since
previous major, as well as major versions"): every autosave is a MINOR version, his save (Ctrl+S, the Save control) a MAJOR one;
majors are kept, minors only since the last major; the text as opened is the baseline ("opened"). The store is under the state dir
(state/scratchpads/<id>/), never beside his file. A pad is temporary (the default) or lasting (the opener's `keep`): a temporary
pad's versions go with its tab; a lasting pad keeps its record and history when closed and comes back as itself when the file is
opened again.

Files are read and written BY ID ONLY — the page never names a path; the only way in is a session's open."""
import hashlib
import os
import re
import secrets
import shutil
import tempfile
import threading
import time

from .seeds import load_json, save_json

MAX_BYTES = 2 * 1024 * 1024
TOO_LARGE = f"larger than {MAX_BYTES // (1024 * 1024)} MiB: too large for a scratchpad"
NOT_TEXT = "not a UTF-8 text file"
NO_FILE = "no such file"
NO_PAD = "no such scratchpad"
MERGE_LATER = "merge needs the opening session's LLM (CFG-1214 slice 2) — overwrite or fork for now"
PREFIX = "pad:"                                  # the tab: pad:<id> (static/pad.js, aos/chatwidgets.py)
CHAT = "chat"
KINDS = ("opened", "minor", "major")
_ID = re.compile(r"^[0-9A-Za-z_-]{1,40}$")      # an id as issued (token_hex), or a test's
_CLEAN = re.compile(r"[\x00-\x1f\x7f]")


def is_tab(t):
    return isinstance(t, str) and t.startswith(PREFIX) and bool(_ID.match(t[len(PREFIX):]))


def key_of(t):
    return t[len(PREFIX):] if is_tab(t) else None


def tab_of(pid):
    return PREFIX + pid


def etag_of(data):
    """The version of a file's bytes: what the tab loaded, what the save must still find on disk."""
    return hashlib.sha1(data).hexdigest()[:16]


def eol_of(text):
    r"""The file's line ending: \r\n when every line break is one, else \n (a textarea always hands back \n)."""
    crlf = text.count("\r\n")
    return "\r\n" if crlf and crlf == text.count("\n") else "\n"


def with_eol(text, eol):
    return text.replace("\r\n", "\n").replace("\n", eol)


def fork_path(path):
    """<dir>/<stem>.fork-<n><ext> next to the file, the first n (from 1) not taken."""
    d, name = os.path.split(path)
    stem, ext = os.path.splitext(name)
    n = 1
    while os.path.exists(os.path.join(d, f"{stem}.fork-{n}{ext}")):
        n += 1
    return os.path.join(d, f"{stem}.fork-{n}{ext}")


# CFG-1713 (Q-1713-FILE): a new, empty scratchpad from the chat's "+" — in <project>/scratchpads/ when the "+" belongs to a project's
# session, else in ~/scratchpads/ — named by the minute, renamed in its own folder when it gets a title
DIR = "scratchpads"
NO_ROOT = "the scratchpads folder is not a folder"
NO_TITLE = "a title, please — letters or digits"
NOT_MADE = "only a scratchpad made from + is renamed — a file a session opened keeps its name"
_SLUG = re.compile(r"[\W_]+")


def _free(d, stem, ext):
    """<stem><ext> in d, else <stem>-2<ext>, -3 …: the first name not taken."""
    n, name = 1, stem + ext
    while os.path.lexists(os.path.join(d, name)):
        n += 1
        name = f"{stem}-{n}{ext}"
    return name


def dated_name(d, t):
    """YYYY-MM-DD-HHMM.md (local time t) in folder d, made unique by -2, -3 … when another pad took that minute."""
    return _free(d, time.strftime("%Y-%m-%d-%H%M", time.localtime(t)), ".md")


def title_slug(title):
    """A title as a file stem: lower case, letters and digits joined by '-', at most 80 — never a path; None when nothing is left."""
    if not isinstance(title, str):
        return None
    s = _SLUG.sub("-", _CLEAN.sub("", title).lower()).strip("-")[:80].strip("-")
    return s or None


def _read(path):
    """(text, etag) of the file, or (None, why): too large, not UTF-8, gone."""
    try:
        if os.path.getsize(path) > MAX_BYTES:
            return None, TOO_LARGE
        with open(path, "rb") as fh:
            data = fh.read(MAX_BYTES + 1)
    except OSError:
        return None, NO_FILE
    if len(data) > MAX_BYTES:
        return None, TOO_LARGE
    try:
        return (data.decode("utf-8"), etag_of(data)), None
    except UnicodeDecodeError:
        return None, NOT_TEXT


def _write(path, text, eol="\n"):
    """The text to the file, in the file's own line ending (eol: the last known one when the file is gone), atomically beside it
    (a symlink is written through); → its etag."""
    old, _ = _read(path)
    data = with_eol(text, eol_of(old[0]) if old else eol).encode("utf-8")
    d = os.path.dirname(path) or "."
    if os.path.islink(path):
        with open(path, "wb") as fh:
            fh.write(data)
        return etag_of(data)
    fd, tmp = tempfile.mkstemp(prefix=os.path.basename(path) + ".", suffix=".pad", dir=d)
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
        try:
            os.chmod(tmp, os.stat(path).st_mode & 0o7777)
        except OSError:
            pass
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    return etag_of(data)


def _clean_rec(pid, r):
    """A record from the file with every part valid (a hand edit never breaks the page), or None."""
    if not (isinstance(pid, str) and _ID.match(pid) and isinstance(r, dict) and isinstance(r.get("path"), str) and os.path.isabs(r["path"])):
        return None
    s = lambda k, n: _CLEAN.sub("", r[k])[:n] if isinstance(r.get(k), str) else ""   # noqa: E731
    return {"path": r["path"], "name": os.path.basename(r["path"]), "project": s("project", 80) or None, "words": s("words", 500),
            "place": s("place", 40) or CHAT, "ts": int(r["ts"]) if isinstance(r.get("ts"), (int, float)) else 0,
            "keep": r.get("keep") is True, "open": r.get("open") is not False, "made": r.get("made") is True}


class Pads:
    """The scratchpads: {id: {path, name, project, words, place, ts, keep, open}}, kept in `path` (state/scratchpads.json) — the open
    ones are the tabs, a closed lasting one keeps its record for its history; the files' versions (etag) read on every view, cached
    by the file's stat; each pad's version store under vroot/<id>/ (state/scratchpads/<id>/)."""

    def __init__(self, path, clock=time.time, token=lambda: secrets.token_hex(6), vroot=None):
        self.path, self.clock, self.token, self.lock = path, clock, token, threading.Lock()
        self.vroot = vroot or os.path.join(os.path.dirname(path) or ".", "scratchpads")
        raw = load_json(path, {})
        raw = raw.get("pads") if isinstance(raw, dict) else None
        self.items = {}
        for pid, r in (raw.items() if isinstance(raw, dict) else ()):
            rec = _clean_rec(pid, r)
            if rec:
                self.items[pid] = rec
        self._ver = {}   # path → (stat signature, etag, line ending): the last version read; kept while the file is gone

    def _save(self):
        save_json(self.path, {"pads": self.items})

    # ---- the files' versions on disk ----
    def _etag(self, path):
        """(etag, missing) — the file's version now; a file gone from disk keeps its last known version, so no poll empties a tab."""
        try:
            st = os.stat(path)
        except OSError:
            had = self._ver.get(path)
            return (had[1] if had else None), True
        sig = (st.st_mtime_ns, st.st_size, st.st_ino)
        had = self._ver.get(path)
        if had and had[0] == sig:
            return had[1], False
        try:
            with open(path, "rb") as fh:
                data = fh.read(MAX_BYTES + 1)
        except OSError:
            return (had[1] if had else None), True
        tag = etag_of(data)
        self._ver[path] = (sig, tag, eol_of(data.decode("utf-8", "replace")))
        return tag, False

    def _view(self, pid, live=True):
        r = self.items[pid]
        out = {"id": pid, "name": r["name"], "path": r["path"], "project": r["project"], "words": r["words"], "place": r["place"], "ts": r["ts"],
               "keep": r["keep"], "made": r.get("made", False)}
        if live:
            out["etag"], out["missing"] = self._etag(r["path"])
        return out

    def view(self, live=True):
        """Every OPEN scratchpad, oldest first; live: with its file's version now (the fleet-state poll), else the record alone."""
        with self.lock:
            return [self._view(pid, live) for pid in sorted(self.items, key=lambda k: (self.items[k]["ts"], k)) if self.items[pid]["open"]]

    def _open_rec(self, pid):
        r = self.items.get(pid) if isinstance(pid, str) else None
        return r if r and r["open"] else None

    # ---- the version store: state/scratchpads/<id>/versions.json + <n>.txt ----
    def _vdir(self, pid):
        return os.path.join(self.vroot, pid)

    def _vindex(self, pid):
        idx = load_json(os.path.join(self._vdir(pid), "versions.json"), {})
        items = [v for v in (idx.get("items") if isinstance(idx, dict) else None) or [] if isinstance(v, dict) and isinstance(v.get("n"), int) and v.get("kind") in KINDS]
        return {"next": idx.get("next") if isinstance(idx, dict) and isinstance(idx.get("next"), int) else (max([v["n"] for v in items] or [0]) + 1), "items": items}

    def _record(self, pid, kind, text):
        """A version of the pad's text: "opened" (the baseline, every time the tab opens), "minor" (an autosave — not the same text
        twice), "major" (his save: the minors before it go) → {n, kind} or None when nothing was recorded."""
        data = text.encode("utf-8")
        tag = etag_of(data)
        idx = self._vindex(pid)
        if kind == "minor" and idx["items"] and idx["items"][-1]["etag"] == tag:
            return None
        d = self._vdir(pid)
        os.makedirs(d, exist_ok=True)
        if kind == "major":
            for v in [x for x in idx["items"] if x["kind"] == "minor"]:
                try:
                    os.unlink(os.path.join(d, f"{v['n']}.txt"))
                except OSError:
                    pass
            idx["items"] = [x for x in idx["items"] if x["kind"] != "minor"]
        n = idx["next"]
        with open(os.path.join(d, f"{n}.txt"), "wb") as fh:
            fh.write(data)
        idx["items"].append({"n": n, "kind": kind, "ts": int(self.clock()), "etag": tag, "size": len(data)})
        idx["next"] = n + 1
        save_json(os.path.join(d, "versions.json"), idx)
        return {"n": n, "kind": kind}

    def _drop_versions(self, pid):
        shutil.rmtree(self._vdir(pid), ignore_errors=True)

    def versions(self, pid):
        """The pad's history, read-only: (200, {ok, keep, open, versions: [{n, kind, ts, etag, size}], oldest first}) or 404."""
        with self.lock:
            r = self.items.get(pid) if isinstance(pid, str) else None
            if not r:
                return 404, {"ok": False, "error": NO_PAD}
            return 200, {"ok": True, "keep": r["keep"], "open": r["open"], "versions": self._vindex(pid)["items"]}

    def version_text(self, pid, n):
        """One version's text, or None (no such pad or version)."""
        with self.lock:
            if not (isinstance(pid, str) and pid in self.items) or not any(v["n"] == n for v in self._vindex(pid)["items"]):
                return None
            try:
                with open(os.path.join(self._vdir(pid), f"{n}.txt"), "rb") as fh:
                    return fh.read().decode("utf-8")
            except OSError:
                return None

    # ---- the pads ----
    def opens_new(self, path):
        """CFG-1715: whether open(path) would make a NEW tab — the file reads as a scratchpad and no open pad shows it already."""
        if _read(path)[1]:
            return False
        with self.lock:
            return not any(r["path"] == path and r["open"] for r in self.items.values())

    def open(self, path, project, words, place, keep=False):
        """A session's text file as a scratchpad in `place` → {ok, id, place, name, keep}; the same file again is the same pad in ITS
        place, the latest opener on record (slice 2's LLM is that session's) — a closed lasting pad comes back as itself, with its
        history; once lasting, lasting. Refused ({ok: False, error}) when it is no scratchpad — too large, not UTF-8, gone — so
        open-file.sh opens it as today."""
        got, why = _read(path)
        if why:
            return {"ok": False, "error": why}
        with self.lock:
            same = next((k for k, r in self.items.items() if r["path"] == path), None)
            pid = same or self.token()
            rec = self.items.get(pid) or {"path": path, "name": os.path.basename(path), "place": place if isinstance(place, str) and place else CHAT,
                                          "keep": False, "open": False, "made": False}
            fresh = not rec["open"]
            rec.update(project=project or None, words=words or "", ts=int(self.clock()), keep=rec["keep"] or keep is True, open=True)
            self.items[pid] = rec
            if fresh:
                self._record(pid, "opened", got[0])
            self._save()
            return {"ok": True, "id": pid, "place": rec["place"], "name": rec["name"], "keep": rec["keep"]}

    def get(self, pid):
        """The tab's text with its version: (200, {ok, text, etag, missing, pad}) — a file gone from disk: "" and missing; or 404."""
        with self.lock:
            if not self._open_rec(pid):
                return 404, {"ok": False, "error": NO_PAD}
            v = self._view(pid)
        got, why = _read(v["path"])
        if why == NO_FILE:
            return 200, {"ok": True, "text": "", "etag": v["etag"], "missing": True, "pad": v}
        if why:
            return 200, {"ok": False, "error": why, "pad": v}
        return 200, {"ok": True, "text": got[0], "etag": got[1], "missing": False, "pad": v}

    def save(self, pid, text, base, major=False):
        """The tab's text to the file, when the file is still the version the tab loaded (base); a file changed meanwhile by another
        program is a conflict: nothing written, the disk version comes back ({ok: False, conflict, theirs, etag}). Written, it is a
        version: minor (an autosave), major (his save) → {ok, etag, version}."""
        with self.lock:
            r = self._open_rec(pid)
            if not r:
                return 404, {"ok": False, "error": NO_PAD}
            now, missing = self._etag(r["path"])
            if not missing and now != base:
                got, why = _read(r["path"])
                return 200, {"ok": False, "conflict": True, "theirs": got[0] if got else "", "etag": now, "error": why or "changed on disk"}
            return self._put(pid, text, "major" if major else "minor")

    def overwrite(self, pid, text):
        """His text wins over the disk version (a conflict's third way): written, a major version — his decision."""
        with self.lock:
            if not self._open_rec(pid):
                return 404, {"ok": False, "error": NO_PAD}
            return self._put(pid, text, "major")

    def _put(self, pid, text, kind):
        path, had = self.items[pid]["path"], self._ver.get(self.items[pid]["path"])
        try:
            tag = _write(path, text, had[2] if had else "\n")   # a file gone from disk is written again in its last known line ending
        except OSError as e:
            return 200, {"ok": False, "error": f"could not write the file: {e.strerror or e}"}
        st = os.stat(path)
        with open(path, "rb") as fh:
            eol = eol_of(fh.read(MAX_BYTES + 1).decode("utf-8", "replace"))
        self._ver[path] = ((st.st_mtime_ns, st.st_size, st.st_ino), tag, eol)
        return 200, {"ok": True, "etag": tag, "version": self._record(pid, kind, text)}

    def fork(self, pid, text):
        """His text as <name>.fork-<n><ext> beside the file, a scratchpad of its own in the same place for the same session (lasting
        when the original is); the file keeps what is on disk → {ok, name, path, pad}."""
        with self.lock:
            src = self._open_rec(pid)
            if not src:
                return 404, {"ok": False, "error": NO_PAD}
            dst, old = fork_path(src["path"]), _read(src["path"])[0]
            try:
                with open(dst, "xb") as fh:   # the file's own line ending, as a save keeps it
                    fh.write(with_eol(text, eol_of(old[0]) if old else "\n").encode("utf-8"))
            except OSError as e:
                return 200, {"ok": False, "error": f"could not write the fork: {e.strerror or e}"}
            nid = self.token()
            self.items[nid] = {"path": dst, "name": os.path.basename(dst), "project": src["project"], "words": src["words"], "place": src["place"],
                               "ts": int(self.clock()), "keep": src["keep"], "open": True, "made": src.get("made", False)}
            self._record(nid, "opened", text)
            self._save()
            return 200, {"ok": True, "name": os.path.basename(dst), "path": dst, "pad": self._view(nid)}

    def new(self, root, project, place):
        """CFG-1713: a new, empty scratchpad — an empty file YYYY-MM-DD-HHMM.md in `root` (the caller's: ~/scratchpads or
        <project>/scratchpads, made when missing) opened as a pad in `place`, `project` its session (None: Home's) → {ok, id, name,
        place}; a root that is no folder is refused. Marked made: a title renames it (rename)."""
        try:
            os.makedirs(root, exist_ok=True)
        except OSError:
            return {"ok": False, "error": NO_ROOT}
        if not os.path.isdir(root):
            return {"ok": False, "error": NO_ROOT}
        with self.lock:
            for _ in range(20):   # another program took the name between the look and the create: the next one
                path = os.path.join(root, dated_name(root, self.clock()))
                try:
                    with open(path, "xb"):
                        break
                except FileExistsError:
                    continue
                except OSError as e:
                    return {"ok": False, "error": f"could not make the file: {e.strerror or e}"}
            else:
                return {"ok": False, "error": "could not find a free name"}
            pid = self.token()
            self.items[pid] = {"path": path, "name": os.path.basename(path), "project": project or None, "words": "",
                               "place": place if isinstance(place, str) and place else CHAT, "ts": int(self.clock()),
                               "keep": False, "open": True, "made": True}
            self._record(pid, "opened", "")
            self._save()
            return {"ok": True, "id": pid, "name": self.items[pid]["name"], "place": self.items[pid]["place"], "path": path, "project": project or None}

    def rename(self, pid, title):
        """CFG-1713 ("renamed when you give it a title"): a made pad's file to <slug of the title>.md in the same folder, -2, -3 …
        when that name is taken — never over another file; the text and the pad stay → {ok, name, path}. A file a session opened
        keeps its name (refused)."""
        slug = title_slug(title)
        with self.lock:
            r = self._open_rec(pid)
            if not r:
                return {"ok": False, "error": NO_PAD}
            if not r.get("made"):
                return {"ok": False, "error": NOT_MADE}
            if not slug:
                return {"ok": False, "error": NO_TITLE}
            d, old = os.path.split(r["path"])
            if old == slug + ".md":
                return {"ok": True, "name": old, "path": r["path"]}
            for _ in range(20):
                dst = os.path.join(d, _free(d, slug, ".md"))
                try:
                    if os.path.exists(r["path"]):
                        os.link(r["path"], dst)   # fails when dst exists: never over another file
                        os.unlink(r["path"])
                    break
                except FileExistsError:
                    continue
                except OSError as e:
                    return {"ok": False, "error": f"could not rename the file: {e.strerror or e}"}
            else:
                return {"ok": False, "error": "could not find a free name"}
            had = self._ver.pop(r["path"], None)   # the same bytes, the same inode: its version is unchanged
            if had:
                self._ver[dst] = had
            r.update(path=dst, name=os.path.basename(dst))
            self._save()
            return {"ok": True, "name": r["name"], "path": dst}

    def set_place(self, pid, place):
        """Its tab's place — the chat or a chat widget — as the page shows it (the widget chosen for it closed meanwhile)."""
        with self.lock:
            if not self._open_rec(pid):
                return False
            self.items[pid]["place"] = place if isinstance(place, str) and place else CHAT
            self._save()
            return True

    def close(self, pid):
        """The tab closed; the file stays as it is. A temporary pad's record and versions go ("thrashed even after use"); a lasting
        one keeps both, closed, and comes back as itself when the file is opened again."""
        with self.lock:
            r = self._open_rec(pid)
            if not r:
                return False
            self._ver.pop(r["path"], None)
            if r["keep"]:
                r["open"] = False
            else:
                del self.items[pid]
                self._drop_versions(pid)
            self._save()
            return True
