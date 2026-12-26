"""His chat lines as MAIL — CFG-1705 (the owner, Q-1705-REDESIGN; docs/research/messaging-review-2026-12-23.md §3-4).

S1 — the ledger. Every line he sends from the page carries a PAGE-MINTED send id (static/sendq.js mintId), and this ledger —
state/sends.json, 0600, written atomically on every change — is what the server dedupes against: the same id a second time
("send again", a retry after a lost answer, a replayed queue entry) is the SAME line, never a new copy (his 2026-12-23 12:11:
one line arrived four times, and a replayed copy closed a question held for AFOS). The view's `sends` come from here (page
ids), each with a `label` the server words from what the line waits on — never "waits for the line before it" about a
predecessor the page no longer shows (his 15:27 complaint).

S3 — the outbox. A line for a session on this machine is a FILE in that session's outbox, the shape of the ask slot of
CFG-1395: `<lines_dir>/<sid>/<seq>.<id>.json` (`<lines_dir>` AND the session dir 0700, file 0600 — the hook reads nothing
that is not exactly that, of its own uid, no symlinks; {"id", "seq", "project", "line", "at", "from"} — `from` is kept for the
record, the hook names him from its own side, AFD_USER_LABEL), written atomically. The session's own hooks (global/hooks/afos-lines.sh) drain the outbox in seq order at a prompt or a tool step,
rename each file `.delivered` and hand the line to the model — the rename IS the acknowledgement, its mtime the delivery
time. Nothing is typed, nothing is guessed from the transcript, and a server restart loses nothing: the files are the truth.
`sync` reads the directory back into the ledger (delivered with its `ack_ms`; `.bad` = the hook could not read it; a file that
vanished = lost), so the queue the page shows, the chat and the console view all read ONE record: a line the files say was
delivered is never listed as queued (his 16:16 complaint). `messages` renders the delivered lines as his user rows for the
views (from the files), `merge` places them among the transcript's rows by time.
"""
import json
import os
import re
import threading
import time
from datetime import datetime, timezone

ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
SEQ_RE = re.compile(r"^(\d{8})\.")
KEEP = 7 * 86400          # s a settled record stays in the ledger — long enough that a stale page's "send again" is still a dup
LISTED = 1800             # s a settled record stays in the view's `sends` (as sends.KEEP did)
TRANSIENT = ("typing", "queued", "held")
LOST = "AFOS restarted while this line was on its way — look at the session's console before you send it again"
UNREADABLE = "the session's hook could not read this line's file and set it aside — look at its console before you send it again"
VANISHED = "this line's file vanished from the session's outbox before its hook read it — look at its console before you send it again"


def valid_id(x):
    """A page-minted send id: 1-64 characters of [A-Za-z0-9_-]. Anything else gets a server-minted one (Mailbox.take_id)."""
    return isinstance(x, str) and bool(ID_RE.match(x))


def iso(t):
    """Epoch seconds as the transcript's timestamp shape, UTC with milliseconds: 2026-12-23T12:04:05.123Z."""
    t = float(t)
    return datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.") + f"{int((t - int(t)) * 1000 + 1e-6):03d}Z"


def _epoch(ts):
    try:
        return datetime.fromisoformat(str(ts).replace("Z", "+00:00")).astimezone(timezone.utc).timestamp()
    except (ValueError, TypeError, AttributeError):
        return None


def merge(messages, mails, key):
    """The view's rows with his delivered lines (`messages()`'s shape) placed among them by time: a transcript row without a
    time follows the row before it; rows before any time come first. `key` is the view's kind field (role | kind)."""
    if not mails:
        return list(messages or [])
    out, i, cur = [], 0, None
    mails = sorted(mails, key=lambda m: m.get("at") or 0)
    rows = [{key: "user", "text": m["text"], "ts": m["ts"], "id": m["id"], "afos": True} for m in mails]
    for m in messages or []:
        e = _epoch(m.get("ts"))
        if e is not None:
            cur = e
        while cur is not None and i < len(mails) and (mails[i].get("at") or 0) < cur:
            out.append(rows[i])
            i += 1
        out.append(m)
    out.extend(rows[i:])
    return out


class Mailbox:
    def __init__(self, state_path, lines_dir=None, who="the user", now=time.time):
        self.path, self.lines_dir, self.who, self._now = state_path, lines_dir, who or "the user", now
        self._lock = threading.RLock()
        self._st = {"seq": 0, "sends": {}}
        self._msgs = {}   # sid → (dir signature, messages): the delivered lines, re-read only when the outbox changed
        self._load()
        self._restart()

    # ---- the file ----
    def _load(self):
        try:
            with open(self.path, encoding="utf-8") as fh:
                st = json.load(fh)
        except (OSError, ValueError):
            return
        if isinstance(st, dict) and isinstance(st.get("sends"), dict):
            self._st = {"seq": int(st.get("seq") or 0), "sends": {k: v for k, v in st["sends"].items() if isinstance(v, dict)}}

    def _save(self):
        d = os.path.dirname(self.path)
        try:
            os.makedirs(d, exist_ok=True)
            tmp = os.path.join(d, f".{os.path.basename(self.path)}.tmp.{os.getpid()}")
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump(self._st, fh, ensure_ascii=False)
            os.replace(tmp, self.path)
            os.chmod(self.path, 0o600)
        except OSError:
            pass

    def _restart(self):
        """A new server on the same state dir: a line that was on its way through a DRIVER (typing, queued or held in the old
        queue — no outbox file, or a file claimed for typing, CFG-1768) is refused as lost (the driver and queue died with the old
        server), listed with its reason and "send again", never typed again by itself; a claimed file goes with it (the hook never
        read it, and nobody will type it now). A line in an outbox is untouched: its file is the truth, `sync` reads it."""
        changed = False
        for rec in self._st["sends"].values():
            f = rec.get("file")
            if rec.get("state") in TRANSIENT and (not f or str(f).endswith(".typing")):
                if f:
                    try:
                        os.remove(f)
                    except OSError:
                        pass
                rec.update(state="refused", why="lost", detail=LOST, hold=None, file=None, at=self._now())
                changed = True
        if changed:
            self._save()

    # ---- ids ----
    def take_id(self, want):
        """The page's id when it is one (valid_id), else a server-minted `srv-<n>` (an older page, a forged value)."""
        with self._lock:
            if valid_id(want):
                return want
            self._st["seq"] += 1
            return f"srv-{self._st['seq']}"

    def known(self, send_id):
        """The record of a send id, or None."""
        with self._lock:
            rec = self._st["sends"].get(send_id)
            return dict(rec) if rec else None

    # ---- records ----
    def open(self, send_id, project, line, state="typing", **extra):
        """A line on its way: its record (state typing | queued | held), replacing a refused one of the same id (his "send again").
        `seq` is its place in the order lines were sent (the view's order; `at` is the time of its last state change)."""
        with self._lock:
            if "seq" not in extra:
                self._st["seq"] += 1
            rec = {"id": send_id, "project": project, "line": line, "state": state, "why": None, "detail": None, "hold": None,
                   "seq": self._st["seq"], "at": self._now(), **extra}
            self._st["sends"][send_id] = rec
            self._prune()
            self._save()
            return dict(rec)

    def update(self, send_id, **fields):
        with self._lock:
            rec = self._st["sends"].get(send_id)
            if rec is None:
                return None
            rec.update(fields)
            self._save()
            return dict(rec)

    def settle(self, send_id, verdict):
        """The driver's verdict (fleet.FleetClient.verdict's shape) for a send: delivered, or refused with why and detail."""
        ok = bool(verdict.get("ok"))
        return self.update(send_id, state="delivered" if ok else "refused", why=None if ok else verdict.get("why"),
                           detail=None if ok else (verdict.get("detail") or None), hold=None, at=self._now())

    def by_field(self, project, key, value):
        """The record of `project` whose field `key` is `value` (e.g. the internal queue id), or None."""
        with self._lock:
            return next((dict(r) for r in self._st["sends"].values() if r.get("project") == project and r.get(key) == value), None)

    def transient(self, project):
        """The records of `project` still on their way, oldest first."""
        with self._lock:
            return sorted((dict(r) for r in self._st["sends"].values() if r.get("project") == project and r.get("state") in TRANSIENT),
                          key=lambda r: r.get("seq", 0))

    def _prune(self):
        cut = self._now() - KEEP
        for k in [k for k, r in self._st["sends"].items() if r.get("state") not in TRANSIENT and r.get("at", 0) < cut]:
            del self._st["sends"][k]

    # ---- the outbox (S3) ----
    def _outdir(self, sid):
        """The outbox dir of `sid`, made and kept his alone: `.lines` AND `.lines/<sid>` real 0700 directories — the hook
        (lib-afos-lines.sh) reads nothing else. os.makedirs' mode reaches the leaf only (the root came out 0755, measured
        2026-12-24), so the root is made and re-chmodded on its own, on every put: a wider dir an older writer left is healed."""
        os.makedirs(self.lines_dir, mode=0o700, exist_ok=True)
        os.chmod(self.lines_dir, 0o700)
        d = os.path.join(self.lines_dir, sid)
        os.makedirs(d, mode=0o700, exist_ok=True)
        os.chmod(d, 0o700)
        return d

    def _next_seq(self, d):
        """The next file seq for an outbox: past the ledger's counter AND past every file already there (a ledger lost with
        files left behind must never sort a new line before an old one)."""
        top = self._st["seq"]
        try:
            for name in os.listdir(d):
                m = SEQ_RE.match(name)
                if m:
                    top = max(top, int(m.group(1)))
        except OSError:
            pass
        self._st["seq"] = top + 1
        return self._st["seq"]

    def put(self, send_id, project, sid, line, origin="tab", wait=None):
        """A line into session `sid`'s outbox: the file, atomically (0600 in a 0700 dir), then its record (state queued)."""
        with self._lock:
            d = self._outdir(sid)
            seq = self._next_seq(d)
            path = os.path.join(d, f"{seq:08d}.{send_id}.json")
            body = {"id": send_id, "seq": seq, "project": project, "line": line, "at": self._now(), "from": self.who}
            tmp = os.path.join(d, f".{seq:08d}.{send_id}.tmp.{os.getpid()}")
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(json.dumps(body, ensure_ascii=False) + "\n")
            os.replace(tmp, path)
            return self.open(send_id, project, line, state="queued", seq=seq, sid=sid, file=path, wait=wait, origin=origin)

    def pending(self, project):
        """The outbox lines of `project` not yet acknowledged, in seq order."""
        with self._lock:
            return sorted((dict(r) for r in self._st["sends"].values() if r.get("project") == project and r.get("state") == "queued"
                           and r.get("file")), key=lambda r: r.get("seq", 0))

    def pending_projects(self):
        """The projects with an outbox line not yet acknowledged (CFG-1765: what the server's mail ticker looks at — nothing else)."""
        with self._lock:
            return sorted({r["project"] for r in self._st["sends"].values() if r.get("state") == "queued" and r.get("file") and r.get("project")})

    def sync(self, sid):
        """The outbox of `sid` read back into the ledger: every queued record whose file is now `.delivered` turns delivered
        (`delivered_at` = the file's mtime, `ack_ms` since it was sent); `.bad` → refused (unreadable); gone → refused (lost).
        The newly delivered records, in seq order."""
        with self._lock:
            d = os.path.join(self.lines_dir, sid)
            try:
                names = set(os.listdir(d))
            except OSError:
                names = set()
            out, changed = [], False
            for rec in sorted(self._st["sends"].values(), key=lambda r: r.get("seq", 0)):
                if rec.get("sid") != sid or rec.get("state") != "queued" or not rec.get("file"):
                    continue
                base = f"{rec['seq']:08d}.{rec['id']}"
                if base + ".delivered" in names:
                    try:
                        at = os.stat(os.path.join(d, base + ".delivered")).st_mtime
                    except OSError:
                        at = self._now()
                    rec.update(state="delivered", delivered_at=at, ack_ms=max(0, int(round((at - rec.get("at", at)) * 1000))), at=self._now())
                    out.append(dict(rec))
                elif base + ".bad" in names:
                    rec.update(state="refused", why="unreadable", detail=UNREADABLE, at=self._now())
                elif base + ".json" not in names:
                    rec.update(state="refused", why="lost", detail=VANISHED, at=self._now())
                else:
                    continue
                changed = True
            if changed:
                self._save()
            return out

    # ---- CFG-1768: a queued line typed as the free session's prompt instead of read by its hook ----
    def claim(self, send_id):
        """A queued line taken back OUT of its session's outbox to be typed as the prompt (the user: "afos commands must be on same
        level as direct console commands"): its file renamed `.typing` — the hook reads `.json` alone, so it can no longer hand the
        line to the model as hook text — and its record `typing`. None when the file is gone (the hook took it meanwhile: `sync`
        reads the ack) or the record is not a queued outbox line."""
        with self._lock:
            rec = self._st["sends"].get(send_id)
            if not rec or rec.get("state") != "queued" or not str(rec.get("file") or "").endswith(".json"):
                return None
            claimed = rec["file"][:-5] + ".typing"
            try:
                os.replace(rec["file"], claimed)
            except OSError:
                return None
            rec.update(state="typing", typed=True, file=claimed, at=self._now())
            self._save()
            return dict(rec)

    def unclaim(self, send_id, why, stop=False):
        """The claimed line back into the outbox — nothing was typed (the driver refused, or another run was in flight): `.typing` →
        `.json`, the record queued again; with `why` the attempt is counted and worded (the label, the backed-off next attempt);
        `stop` marks a reason that can never clear (no tmux pane): no further attempt — the hook takes the line at the next step."""
        with self._lock:
            rec = self._st["sends"].get(send_id)
            if not rec or not str(rec.get("file") or "").endswith(".typing"):
                return None
            path = rec["file"][:-7] + ".json"
            try:
                os.replace(rec["file"], path)
            except OSError:
                pass
            fields = {"state": "queued", "file": path, "at": self._now()}
            if why:
                fields.update(nudges=int(rec.get("nudges") or 0) + 1, nudged_at=self._now(), nudge_why=why)
            if stop:
                fields["nudge_stop"] = True
            rec.update(fields)
            self._save()
            return dict(rec)

    def typed(self, send_id):
        """The claimed line typed as the prompt: its `.typing` file removed — the transcript carries his row, a `.delivered` file
        would draw it twice — and the record delivered."""
        with self._lock:
            rec = self._st["sends"].get(send_id)
            if rec is None:
                return None
            f = rec.get("file")
            if f and str(f).endswith(".typing"):
                try:
                    os.remove(f)
                except OSError:
                    pass
            rec.update(state="delivered", file=None, why=None, detail=None, hold=None, at=self._now())
            self._save()
            return dict(rec)

    def refuse(self, send_id, why, detail):
        """A line nobody will read or type (its session ended; typed with no proof it was taken, CFG-1768 F3): its file — a queued
        `.json`, a claimed `.typing` — taken back, its record refused — "send again" re-arms it."""
        with self._lock:
            rec = self._st["sends"].get(send_id)
            if rec is None:
                return None
            if rec.get("file") and rec.get("state") in ("queued", "typing"):
                try:
                    os.remove(rec["file"])
                except OSError:
                    pass
            return self.update(send_id, state="refused", why=why, detail=detail, hold=None, file=None, at=self._now())

    def messages(self, sid):
        """His delivered lines for session `sid`, from the `.delivered` files (the truth, whatever the ledger remembers), in seq
        order: {id: "afos:<send id>", text, ts (ISO), at (epoch)} — re-read only when the outbox changed."""
        d = os.path.join(self.lines_dir, sid)
        try:
            st = os.stat(d)
            sig = (st.st_mtime_ns, len(os.listdir(d)))
        except OSError:
            return []
        with self._lock:
            hit = self._msgs.get(sid)
            if hit and hit[0] == sig:
                return list(hit[1])
            out = []
            for name in sorted(os.listdir(d)):
                if not name.endswith(".delivered"):
                    continue
                p = os.path.join(d, name)
                try:
                    with open(p, encoding="utf-8") as fh:
                        rec = json.load(fh)
                    at = os.stat(p).st_mtime
                    out.append({"id": "afos:" + str(rec.get("id") or name.split(".", 1)[1][:-10]), "text": str(rec.get("line") or ""), "ts": iso(at), "at": at})
                except (OSError, ValueError, AttributeError, IndexError):
                    continue
            self._msgs[sid] = (sig, out)
            return list(out)

    def prune(self):
        """Housekeeping: `.delivered` and `.bad` files older than KEEP go (their lines left the views long ago), and an outbox
        dir they leave empty goes with them. An undelivered `.json` is never pruned, however old. The files removed."""
        n, cut = 0, self._now() - KEEP
        try:
            sids = os.listdir(self.lines_dir)
        except OSError:
            return 0
        for sid in sids:
            d = os.path.join(self.lines_dir, sid)
            try:
                names = os.listdir(d)
            except OSError:
                continue
            for name in names:
                if not name.endswith((".delivered", ".bad")):
                    continue
                p = os.path.join(d, name)
                try:
                    if os.stat(p).st_mtime < cut:
                        os.remove(p)
                        n += 1
                except OSError:
                    pass
            try:
                if not os.listdir(d):
                    os.rmdir(d)
                    self._msgs.pop(sid, None)
            except OSError:
                pass
        return n

    # ---- the view ----
    def of(self, project, labeler=None):
        """For the page: `project`'s sends still on their way, and those settled within LISTED seconds — oldest first, each
        {id, state, why, detail, label[, hold]}; `labeler(rec)` words what a line waits on (None → no label)."""
        with self._lock:
            cut = self._now() - LISTED
            recs = sorted((r for r in self._st["sends"].values() if r.get("project") == project
                           and (r.get("state") in TRANSIENT or r.get("at", 0) >= cut)), key=lambda r: r.get("seq", 0))
            out = []
            for r in recs:
                label = labeler(r) if labeler else None
                if label is None and r.get("state") == "delivered":
                    label = "delivered"
                e = {"id": r["id"], "state": r["state"], "why": r.get("why"), "detail": r.get("detail"), "label": label}
                if r.get("hold"):
                    e["hold"] = r["hold"]
                out.append(e)
            return out
