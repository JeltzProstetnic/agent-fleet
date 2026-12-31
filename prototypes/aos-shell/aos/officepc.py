"""A PC document in the embedded office (CFG-1507 C4; the owner's Q-1507-PCFILES: documents from his PC are written straight back to
the PC — not a Z8 copy he saves back himself).

AFOS runs on the Z8; the document lives on his PC (`C:\\…`: the recent list, a pinned document, an open-file.sh `win` path). It is
fetched ONCE over the existing hop (aos/winremote.PcLink → afos-remote.sh `win.file read` → aos/winhelper on WSL, /mnt/<drive>) into a
0600 copy under <state>/office/pc/<token>/<name> — CODE reads and writes that copy through the WOPI host (aos/wopi.py) — and every
save CODE makes is written straight back (`win.file write`) BEFORE the copy is replaced, with the stamp of the last read or write
(`known`): the PC's file changed meanwhile (his desktop Word) answers a conflict, which the WOPI host hands CODE as 409
COOLStatusCode 1010 — CODE asks him, and his "overwrite" comes back as the retry without a stamp, which writes without `known`.
The PC off (asleep, powered down): the save stays on the Z8 (CODE sees a saved document), the record is PENDING (the page's tab
says so), the journal <dir>/pending.json names it across restarts, and `flush` writes it back when the PC answers again — a
conflict there leaves it pending for his call. Nothing of this leaves his two machines: the bytes travel the ssh hop and loopback."""
import base64
import json
import os
import re
import secrets
import tempfile
import threading
import time

from . import office, wopi
from .seeds import save_json

_DRIVE = re.compile(r"^[A-Za-z]:\\")
NOT_PC = "a PC document is a drive path with an office extension (C:\\...)"
MAX_BYTES = wopi.MAX_BYTES


def pc_path_ok(win):
    """A plain Windows drive path to an office document: `C:\\…\\x.docx`, no UNC, no climb, no control characters."""
    if not isinstance(win, str) or not _DRIVE.match(win) or not office.is_office(win) or len(win) > 1024:
        return False
    parts = win[3:].split("\\")
    return not any(p in ("", ".", "..") or "/" in p or any(ord(c) < 32 for c in p) for p in parts)


class PcFiles:
    def __init__(self, link, dir_, clock=time.time):
        """link: aos/winremote.PcLink (the hop). dir_: <state>/office — the copies under pc/, the journal pending.json."""
        self.link, self.dir, self.clock, self.max_bytes = link, dir_, clock, MAX_BYTES
        self.lock = threading.Lock()
        self.copies = {}    # win path → local copy (this process; a restart fetches anew)
        self.stamps = {}    # win path → {"mtime", "size"} of the PC's file as last read or written
        self.hosts = {}     # record id → the wopi.Host that marks it
        self.asked = {}     # record id → a 409 went to CODE for a pending copy: its next unchecked save is his overwrite
        self.journal = self._load()

    # ---- fetching ----
    def fetch(self, win):
        """The PC's document as a local copy for the WOPI host → (path, None) or (None, why: PC off, refused, too large)."""
        if not pc_path_ok(win):
            return None, NOT_PC
        r = self.link.call("win.file", {"cmd": "read", "path": win})
        if not r.get("ok"):
            return None, str(r.get("error") or "the PC did not give the document")[:200]
        try:
            data = base64.b64decode(r.get("data") or "", validate=True)
        except (TypeError, ValueError):
            return None, "the PC's answer was not the document"
        if not data or len(data) > self.max_bytes:
            return None, wopi.TOO_LARGE if data else "the PC gave an empty document"
        with self.lock:
            local = self.copies.get(win) or self._place(win)
            self._write(local, data)
            self.copies[win] = local
            self.stamps[win] = {"mtime": str(r.get("mtime")), "size": r.get("size")}
        return local, None

    def _place(self, win):
        d = os.path.join(self.dir, "pc", secrets.token_hex(6))
        os.makedirs(d, mode=0o700, exist_ok=True)
        return os.path.join(d, os.path.basename(win.replace("\\", "/")))

    @staticmethod
    def _write(local, data):
        fd, tmp = tempfile.mkstemp(prefix=".pc-", dir=os.path.dirname(local))
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
        os.chmod(tmp, 0o600)
        os.replace(tmp, local)

    # ---- the sink: every save goes to the PC first ----
    def sink(self, win, fid, host):
        """The wopi.Host sink for that PC document: fid is the record's id (or a callable giving it — the record exists after
        open()), host the wopi.Host whose view shows `pending`."""
        def run(body, checked):
            rid = fid() if callable(fid) else fid
            self.hosts[rid] = host
            return self._store(win, rid, body, checked)
        return run

    def _store(self, win, rid, body, checked):
        """→ None when the save may go on (written to the PC, or kept pending while the PC is off), else the answer for CODE.
        `checked`: CODE sent its stamp (a retry after its conflict dialog comes without one = his overwrite). A PENDING copy's
        unchecked save is not his choice yet — the PC's file may have moved on while it waited — so it still carries the stamp;
        once a 409 went to CODE for it (CODE asks him), the next unchecked save is the overwrite."""
        with self.lock:
            local, stamp, pending = self.copies.get(win), self.stamps.get(win), rid in self.journal
            force = not checked and (not pending or self.asked.get(rid, False))
        payload = {"cmd": "write", "path": win, "data": base64.b64encode(body).decode("ascii")}
        if stamp and not force:
            payload["known"] = stamp
        r = self.link.call("win.file", payload)
        if r.get("off"):
            self._pend(rid, win, local)
            return None
        if r.get("conflict"):
            with self.lock:
                self.asked[rid] = True
            return 409, {"COOLStatusCode": wopi.CONFLICT, "LastModifiedTime": wopi.stamp(os.stat(local).st_mtime_ns) if local and os.path.exists(local) else ""}, "application/json"
        if not r.get("ok"):
            return 500, {"error": f"not saved to the PC: {str(r.get('error') or 'refused')[:160]}"}, "application/json"
        with self.lock:
            self.stamps[win] = {"mtime": str(r.get("mtime")), "size": r.get("size")}
            self.asked.pop(rid, None)
        self._unpend(rid)
        return None

    # ---- pending: saved on the Z8 while the PC was off ----
    def _pend(self, rid, win, local):
        with self.lock:
            if rid not in self.journal:
                self.journal[rid] = {"win": win, "local": local, "since": self.clock(), "name": os.path.basename(local or win.replace("\\", "/"))}
                self._save()
        self._mark(rid, True)

    def _unpend(self, rid):
        with self.lock:
            gone = self.journal.pop(rid, None) is not None
            if gone:
                self._save()
        self._mark(rid, False)

    def _mark(self, rid, pending):
        h = self.hosts.get(rid)
        if h is not None:
            h.mark(rid, pending=pending)

    def pending(self):
        """What waits to be written back, oldest first: {id, name, since, conflict} — conflict: the last flush found the PC's file
        changed (his call: the editor's next save goes through CODE's conflict dialog)."""
        with self.lock:
            return [{"id": k, "name": v["name"], "since": v["since"], "conflict": bool(v.get("conflict"))}
                    for k, v in sorted(self.journal.items(), key=lambda kv: kv[1]["since"])]

    def flush(self):
        """Write every pending copy back now → {written: [ids], conflicts: [ids], waiting: [ids]} (waiting: the PC still off).
        Always with the stamp: a flush is never his overwrite."""
        out = {"written": [], "conflicts": [], "waiting": []}
        with self.lock:
            items = list(self.journal.items())
        for rid, j in items:
            try:
                with open(j["local"], "rb") as fh:
                    data = fh.read()
            except (OSError, TypeError):
                self._unpend(rid)   # the copy is gone (the record closed and cleaned): nothing to write back
                continue
            payload = {"cmd": "write", "path": j["win"], "data": base64.b64encode(data).decode("ascii")}
            with self.lock:
                stamp = self.stamps.get(j["win"])
            if stamp:
                payload["known"] = stamp
            r = self.link.call("win.file", payload)
            if r.get("off"):
                out["waiting"].append(rid)
            elif r.get("conflict"):
                with self.lock:
                    j["conflict"] = True
                    self._save()
                out["conflicts"].append(rid)
            elif r.get("ok"):
                with self.lock:
                    self.stamps[j["win"]] = {"mtime": str(r.get("mtime")), "size": r.get("size")}
                self._unpend(rid)
                out["written"].append(rid)
            else:
                out["waiting"].append(rid)
        return out

    # ---- the journal on disk ----
    def _load(self):
        try:
            with open(os.path.join(self.dir, "pending.json"), encoding="utf-8") as fh:
                j = json.load(fh)
        except (OSError, ValueError):
            return {}
        return {k: v for k, v in j.items() if isinstance(v, dict) and isinstance(v.get("win"), str)} if isinstance(j, dict) else {}

    def _save(self):
        os.makedirs(self.dir, mode=0o700, exist_ok=True)
        save_json(os.path.join(self.dir, "pending.json"), self.journal)
