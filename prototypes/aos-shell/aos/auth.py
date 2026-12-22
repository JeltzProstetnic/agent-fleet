"""The passkey store behind the public listener (CFG-1302 S4, design §4): what lives in state/auth/, mode 0600, and the rules
of a session.

- Enrolment tokens: `afos-enrol` (tools/afos-enrol.py) or a logged-in page writes a one-time token, valid ENROL_TTL (10 min);
  the register route consumes it. Only its hash is stored, so the file is read fresh on every check (the CLI is another process).
- Challenges: 32 random bytes, CHALLENGE_TTL (2 min), single use, bound to the pre-login cookie's hash and the flow; kept in
  memory only (one server process issues and consumes them). Caps (review 2026-12-18 #2): PER_COOKIE outstanding per pre-login
  cookie, its own oldest going first; PER_IP per client network (the PROXY line's address, its /24 or /64 — INF-259 M3(a)
  #3), beyond which that network is refused; MAX_CHALLENGES in all, a backstop that drops first a challenge that is not its
  cookie's newest and else the globally oldest — a full table never refuses everybody.
- Credentials: {id, spki, alg, counter, label, created, last_used}; one user handle for the whole installation.
- Sessions: a 32-byte token in the `__Host-afos` cookie (Secure, HttpOnly, SameSite=Strict), its hash the key of the table.
  Lifetimes (Q-1302-8): MAX_AGE 30 days for every kind; every session (a phone's too since INF-259 M3(a) #1) is refused
  after DESKTOP_IDLE (12 h) without a request, so the passkey is asked again; a phone session is also locked by the page when AFOS goes behind another app and a fresh
  assertion makes a new one. `seen` is written at most once a minute. `verified` is when its passkey was checked: adding a
  passkey or a device link needs that within FRESH (5 min) — review 2026-12-18 #3; typing into a session, starting or stopping
  one, the PC's windows (authroutes.Public.door) need it within REAUTH (15 min) — INF-259 M3, the owner's Q-M3C.
- The files are changed under state/auth/.lock (fcntl.flock) as well as this process's lock, so the CLI and the server never
  write over each other's read (review 2026-12-18 #4: a `logout --all` undone by a concurrent `seen` touch)."""
import contextlib
import fcntl
import hashlib
import hmac
import ipaddress
import json
import os
import secrets
import threading
import time

SESSION_COOKIE, PRE_COOKIE = "__Host-afos", "__Host-afos-pre"
MAX_AGE, DESKTOP_IDLE, CHALLENGE_TTL, ENROL_TTL, PRE_TTL = 30 * 86400, 12 * 3600, 120, 600, 600
MAX_CHALLENGES, PER_COOKIE, PER_IP, SEEN_EVERY, FRESH = 1024, 4, 16, 60, 300
REAUTH = 15 * 60   # s: the owner's Q-M3C "Passkey every 15 min" — the high-impact verbs on :8441 need a passkey check this recent
KINDS = ("phone", "desktop")
ALG_NAMES = {-7: "ES256", -8: "EdDSA", -257: "RS256"}


def set_cookie(name, value, max_age):
    return f"{name}={value}; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age={int(max_age)}"


def clear_cookie(name):
    return set_cookie(name, "", 0)


def cookies(header):
    """The Cookie header as a dict; pairs without a name or a value are dropped, an absurd header gives nothing."""
    if not isinstance(header, str) or not header or len(header) > 4096:
        return {}
    out = {}
    for part in header.split(";"):
        name, sep, value = part.strip().partition("=")
        if sep and name and value:
            out.setdefault(name, value)
    return out


def _hash(token):
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def valid(rec, now):
    """The session policy alone: a record is valid while it is not locked, younger than MAX_AGE, not from the future, and —
    a desktop — seen within DESKTOP_IDLE."""
    if not isinstance(rec, dict) or rec.get("locked") or rec.get("kind") not in KINDS:
        return False
    try:
        created, seen = float(rec["created"]), float(rec["seen"])
    except (KeyError, TypeError, ValueError):
        return False
    if created > now + 1 or seen > now + 1 or now - created > MAX_AGE:
        return False
    # every kind: 12 h idle asks for the passkey again — the phone too since the review INF-259 M3(a) #1 (Q-1302-8's option
    # (a) is "30 days, re-check after 12 h idle"; the phone's lock behind another app is a client beacon the server cannot rely on)
    return now - seen <= DESKTOP_IDLE


def bucket(ip):
    """The challenge table's bucket for a client address (INF-259 M3(a) #3): its /24 (IPv4) or /64 (IPv6) — one network is
    one bucket, so an IPv6 /64's 2^64 addresses are not 2^64 buckets. Anything that is no address (PROXY UNKNOWN) is itself."""
    try:
        a = ipaddress.ip_address(str(ip))
    except ValueError:
        return str(ip or "unknown")
    if a.version == 6 and a.ipv4_mapped:
        a = a.ipv4_mapped
    return str(ipaddress.ip_network(f"{a}/{24 if a.version == 4 else 64}", strict=False))


class Auth:
    def __init__(self, state_dir, now=time.time):
        self.dir = os.path.join(state_dir, "auth")
        self.now = now
        os.makedirs(self.dir, mode=0o700, exist_ok=True)
        os.chmod(self.dir, 0o700)
        self._lock = threading.RLock()
        self._depth = 0
        self._lockfile = os.path.join(self.dir, ".lock")
        fd = os.open(self._lockfile, os.O_RDWR | os.O_CREAT, 0o600)
        os.chmod(self._lockfile, 0o600)
        os.close(fd)
        self._challenges = {}   # challenge → {flow, pre, ip, expires}

    @contextlib.contextmanager
    def _locked(self):
        """The store's lock for a read-modify-write: this process's threads (the RLock) and the other process — the CLI or
        the server — through fcntl.flock on .lock, held from the load to the save. Re-entrant: an inner call rides along."""
        with self._lock:
            fd = None
            if not self._depth:
                fd = os.open(self._lockfile, os.O_RDWR | os.O_CREAT, 0o600)
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX)
                except BaseException:
                    os.close(fd)
                    raise
            self._depth += 1
            try:
                yield
            finally:
                self._depth -= 1
                if fd is not None:
                    os.close(fd)   # closing the descriptor releases the flock

    # ---- files ----
    def _load(self, name, default):
        try:
            with open(os.path.join(self.dir, name), encoding="utf-8") as fh:
                d = json.load(fh)
            return d if isinstance(d, dict) else dict(default)
        except (OSError, ValueError):
            return dict(default)

    def _save(self, name, obj):
        path = os.path.join(self.dir, name)
        tmp = f"{path}.{os.getpid()}.tmp"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(obj, fh, indent=1, sort_keys=True)
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)

    # ---- enrolment tokens ----
    def _enrol(self):
        d = self._load("enrol.json", {"tokens": {}})
        now = self.now()
        d["tokens"] = {h: t for h, t in (d.get("tokens") or {}).items() if isinstance(t, dict) and float(t.get("expires", 0)) > now}
        return d

    def enrol_token(self, label=""):
        """A one-time token for the link `https://<origin>/enrol#t=<token>`, valid ENROL_TTL."""
        with self._locked():
            d = self._enrol()
            tok = secrets.token_urlsafe(32)
            d["tokens"][_hash(tok)] = {"label": str(label or "")[:80], "expires": self.now() + ENROL_TTL}
            self._save("enrol.json", d)
            return tok

    def enrol_valid(self, token):
        return isinstance(token, str) and bool(token) and _hash(token) in self._enrol()["tokens"]

    def enrol_consume(self, token):
        with self._locked():
            d = self._enrol()
            if not isinstance(token, str) or not token or _hash(token) not in d["tokens"]:
                return False
            del d["tokens"][_hash(token)]
            self._save("enrol.json", d)
            return True

    def enrol_tokens(self):
        return [{"label": t["label"], "expires": t["expires"]} for t in self._enrol()["tokens"].values()]

    # ---- challenges ----
    def challenge(self, flow, pre, ip=None):
        """A fresh challenge for this pre-login cookie from this client address, or None when the address has PER_IP
        outstanding already or the table is full with every cookie's newest (the caller answers 429). The cookie's own
        oldest goes when it has PER_COOKIE; nothing of another cookie's is ever dropped for a newcomer but under the
        global backstop, and then only a challenge that is not its cookie's newest (review 2026-12-18 #2)."""
        with self._lock:
            now = self.now()
            self._challenges = {c: r for c, r in self._challenges.items() if r["expires"] > now}
            pre_h, ip = _hash(str(pre)), bucket(ip or "unknown")
            mine = [c for c, r in self._challenges.items() if r["pre"] == pre_h]
            for c in mine[:max(0, len(mine) + 1 - PER_COOKIE)]:
                del self._challenges[c]
            if sum(1 for r in self._challenges.values() if r["ip"] == ip) >= PER_IP:
                return None
            while len(self._challenges) >= MAX_CHALLENGES:   # full: room is made, never a refusal for all (INF-259 M3(a) #3)
                if not self._drop_one():
                    del self._challenges[next(iter(self._challenges))]   # every cookie has one: the globally oldest goes
            ch = secrets.token_urlsafe(32)
            self._challenges[ch] = {"flow": flow, "pre": pre_h, "ip": ip, "expires": now + CHALLENGE_TTL}
            return ch

    def _drop_one(self):
        """Room for one more under the global cap: the oldest challenge that is not its cookie's newest; False when every
        cookie has exactly one — nobody's only live challenge is ever dropped."""
        newest = {r["pre"]: c for c, r in self._challenges.items()}   # insertion order: the last seen per cookie is its newest
        keep = set(newest.values())
        for c in self._challenges:
            if c not in keep:
                del self._challenges[c]
                return True
        return False

    def take_challenge(self, challenge, flow, pre):
        """Consume the challenge: True once, for its flow and its pre-login cookie, within CHALLENGE_TTL."""
        with self._lock:
            rec = self._challenges.get(challenge) if isinstance(challenge, str) else None
            if rec is None:
                return False
            if rec["flow"] != flow or not hmac.compare_digest(rec["pre"], _hash(str(pre))):
                return False
            del self._challenges[challenge]
            return rec["expires"] > self.now()

    # ---- credentials ----
    def _creds(self):
        d = self._load("credentials.json", {"user": "", "credentials": []})
        d["credentials"] = [c for c in (d.get("credentials") or []) if isinstance(c, dict) and isinstance(c.get("id"), str)]
        return d

    def user_handle(self):
        with self._locked():
            d = self._creds()
            if not d.get("user"):
                d["user"] = secrets.token_urlsafe(16)
                self._save("credentials.json", d)
            return d["user"]

    def credentials(self):
        return [{"id": c["id"], "label": c.get("label", ""), "alg": ALG_NAMES.get(c.get("alg"), str(c.get("alg"))),
                 "created": c.get("created"), "last_used": c.get("last_used"), "counter": c.get("counter", 0)} for c in self._creds()["credentials"]]

    def credential(self, cred_id):
        return next((c for c in self._creds()["credentials"] if c["id"] == cred_id), None)

    def add_credential(self, record, label=""):
        with self._locked():
            d = self._creds()
            if any(c["id"] == record["id"] for c in d["credentials"]):
                raise ValueError("a credential with this id exists")
            rec = dict(record, label=str(label or "")[:80], created=self.now(), last_used=None)
            d["credentials"].append(rec)
            self._save("credentials.json", d)
            return rec

    def touch_credential(self, cred_id, counter):
        with self._locked():
            d = self._creds()
            for c in d["credentials"]:
                if c["id"] == cred_id:
                    c["counter"], c["last_used"] = int(counter), self.now()
            self._save("credentials.json", d)

    def revoke(self, cred_id):
        """Drop the credential and every session it made; False when there is none."""
        with self._locked():
            d = self._creds()
            keep = [c for c in d["credentials"] if c["id"] != cred_id]
            if len(keep) == len(d["credentials"]):
                return False
            d["credentials"] = keep
            self._save("credentials.json", d)
            s = self._sessions()
            s["sessions"] = {h: r for h, r in s["sessions"].items() if r.get("cred") != cred_id}
            self._save("sessions.json", s)
            return True

    # ---- sessions ----
    def _sessions(self):
        d = self._load("sessions.json", {"sessions": {}})
        now = self.now()
        d["sessions"] = {h: r for h, r in (d.get("sessions") or {}).items()
                         if isinstance(r, dict) and now - float(r.get("created", 0)) <= MAX_AGE}
        return d

    def new_session(self, cred_id, kind, label=""):
        if kind not in KINDS:
            raise ValueError(f"a session is a phone or a desktop, not {kind!r}")
        with self._locked():
            d = self._sessions()
            tok = secrets.token_urlsafe(32)
            now = self.now()
            d["sessions"][_hash(tok)] = {"cred": cred_id, "kind": kind, "label": str(label or "")[:80], "created": now, "seen": now,
                                         "verified": now, "locked": False}
            self._save("sessions.json", d)
            return tok

    def fresh(self, rec, window=FRESH):
        """True while the session's passkey check (`verified`; its creation for a record without one) is within `window` —
        FRESH for adding a passkey or a device link, REAUTH for the high-impact verbs on :8441 (INF-259 M3, Q-M3C)."""
        if not isinstance(rec, dict):
            return False
        try:
            return self.now() - float(rec.get("verified", rec.get("created"))) <= window
        except (TypeError, ValueError):
            return False

    def session(self, token, touch=True):
        """The valid session a cookie names, its `seen` refreshed (written at most every SEEN_EVERY s); None otherwise.
        touch=False for a request that is not his activity (a hidden page's alive beat): read, not refreshed."""
        if not isinstance(token, str) or not 20 <= len(token) <= 64:
            return None
        with self._locked():
            d = self._sessions()
            rec = d["sessions"].get(_hash(token))
            now = self.now()
            if not valid(rec, now):
                return None
            if touch and now - float(rec["seen"]) > SEEN_EVERY:
                rec["seen"] = now
                self._save("sessions.json", d)
            return dict(rec)

    def lock(self, token):
        """The page went behind another app (a phone): the session answers nothing until a fresh assertion made a new one."""
        with self._locked():
            d = self._sessions()
            rec = d["sessions"].get(_hash(token)) if isinstance(token, str) else None
            if rec is None:
                return False
            rec["locked"] = True
            self._save("sessions.json", d)
            return True

    def logout(self, token):
        with self._locked():
            d = self._sessions()
            if not isinstance(token, str) or d["sessions"].pop(_hash(token), None) is None:
                return False
            self._save("sessions.json", d)
            return True

    def sessions(self):
        return [{"id": h[:12], "cred": r.get("cred"), "kind": r.get("kind"), "label": r.get("label", ""), "created": r.get("created"),
                 "seen": r.get("seen"), "locked": bool(r.get("locked"))} for h, r in self._sessions()["sessions"].items()]

    def revoke_session(self, short_id):
        """Drop the sessions whose short id (the first 12 hex digits of the hash) is given; the number dropped."""
        with self._locked():
            d = self._sessions()
            gone = [h for h in d["sessions"] if isinstance(short_id, str) and len(short_id) >= 6 and h.startswith(short_id)]
            for h in gone:
                del d["sessions"][h]
            if gone:
                self._save("sessions.json", d)
            return len(gone)

    def logout_all(self):
        with self._locked():
            d = self._sessions()
            n = len(d["sessions"])
            d["sessions"] = {}
            self._save("sessions.json", d)
            return n
