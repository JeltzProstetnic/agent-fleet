"""The hands broker (CFG-1328 slice 1, UN-131 / UN-027 / UN-012): the AFOS server's end of the afos-hands extension, and
the one door the fleet's callers use to fill a form in a tab AFOS opened while the user watches.

Two tokens, both 0600 files in <state>/hands/, created on first start and kept (a restart keeps the extension paired):
- pairing.token — the extension's. Pasted once into its options page. Never sent: both sides prove it by HMAC over the
  other's nonce (hello → welcome(proof, nonce) → auth(proof) → ready), so a stranger server and a stranger extension
  both fail, and the door opens for the extension's own origin (chrome-extension://) only.
- caller.token — the fleet's (tools/hands.py, a session). X-Hands-Key on /api/hands/call and /api/hands/status.
Commands: tabs · open · form.read · form.fill · highlight · release (the callers'); dock.* (the page's docked websites,
aos/dock.py, relayed only — never through the callers' door). The policy (aos/handspolicy.py) runs here again on
everything the browser answers and on everything a caller asks: a form.read never carries any field value (review
round 3: `filled: true|false` only; a fill answers `landed: {ref: true|false}`, never what landed), a secret or unknown
field — or a card number split across neighbouring fields — is never sent to the browser, a never-stored origin's secret
fields are not even reported as empty or filled. The fleet never presses submit; a page that submits or saves on its own
when a field changes is stopped and reported — from the first fill until the user's first input in the tab (or the
release), the extension blocks that tab's non-GET requests and frame navigations, and his own Send goes out (a field
whose inline handler would send is skipped by name). The user's Esc (or any key or click
of his, in any frame of the tab) stops the tab, and — Q-1328-11, the DEV — ONLY HIS OWN Resume lifts that stop: his click on the
red "stopped" mark of the tab's button in AFOS (POST /api/hands/resume from the AFOS page's own origin, then the extension,
which wants his press on that Resume seen in the AFOS tab itself) or on the banner "Fleet stopped here — Resume" the
extension puts into the page (its own UI, his trusted press; it reports `resumed`). A caller's `release` still ends a
take-over and lifts a stop the PAGE caused (it tried to send, submit, navigate, cover the view) — never one that is his: a
stop is his from his first press in that tab on (the extension says user=true), whatever reason came first. Every
take-over is a line in <state>/hands/log.jsonl (UN-110 style: counts and sites, never a value)."""
import hashlib
import hmac
import json
import os
import secrets
import threading
import time
import urllib.parse

from . import extcheck, handspolicy as hp, websites, wsock

COMMANDS = ("tabs", "open", "form.read", "form.fill", "highlight", "release")
CALLER_FILE, PAIRING_FILE, NEVER_FILE, LOG_FILE = "caller.token", "pairing.token", "never-stored.json", "log.jsonl"
ORIGIN_FILE = "extension.origin"   # the first extension that paired: only its id may knock again (review finding 5)
EXT_ORIGIN = "chrome-extension://"
HELLO_TIMEOUT, IDLE_TIMEOUT = 8.0, 120.0
CLOSE_BAD_HELLO, CLOSE_TOKEN, CLOSE_REPLACED = 4400, 4401, 4409
NO_EXTENSION = "no browser paired: the AFOS hands extension is not connected"
NO_ANSWER = "the browser did not answer in time"
USER_STOP = "the user took over this tab"
STOPPED = "stopped by the user: he took over this tab — only his own Resume (in AFOS or on the page) lifts it"
NOT_STOPPED = "this tab is not stopped"
READ_FIRST = "read the form first (form.read of this tab)"
PACE_DEFAULT, PACE_MAX, HIGHLIGHT_MS = 350, 3000, 1500
BAD_JSON = (ValueError, RecursionError)   # json.loads raises RecursionError on deep nesting (review finding 5)


def stop_error(reason, user=False):
    if user or reason == USER_STOP:
        return STOPPED if reason == USER_STOP else f"stopped: {reason} — and then by the user: only his own Resume lifts it"
    return f"stopped: {reason} — release the tab before another fill"


def afos_origins(port, origins=None):
    """What the extension marks AFOS pages by (the `ready` policy): the loopback pair on the port, as always — plus the
    configured origins when the server has a table (aos/origins.py, CFG-1302 S1)."""
    return list(origins.hands_origins) if origins is not None else [f"http://127.0.0.1:{port}", f"http://localhost:{port}"]


def proof(token, text):
    return hmac.new(token.encode("utf-8"), text.encode("utf-8"), hashlib.sha256).hexdigest()


def site_of(url):
    """scheme://host[:port] of an address, or "" — what the log and the extension's tab list carry, never the path."""
    try:
        p = urllib.parse.urlsplit(url if isinstance(url, str) else "")
    except ValueError:
        return ""
    return f"{p.scheme}://{p.netloc}" if p.scheme and p.netloc else ""


def token_file(path):
    """The token in the file, or a new one written 0600 (the presence service's key-file pattern)."""
    try:
        with open(path, encoding="utf-8") as fh:
            t = fh.read().strip()
        if t:
            return t
    except OSError:
        pass
    t = secrets.token_urlsafe(32)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(t + "\n")
    os.chmod(path, 0o600)
    return t


class Link:
    def __init__(self, ws, version=None):
        self.ws = ws
        self.version = version   # what the extension's manifest says, from its hello (afos-hands 0.12 on); None before

    def send(self, obj):
        self.ws.send_json(obj)


class Hands:
    def __init__(self, state_dir, policy_path, clock=time.time, timeout=25.0):
        os.makedirs(state_dir, exist_ok=True)
        self.dir, self.policy_path, self.clock, self.timeout = state_dir, policy_path, clock, timeout
        self.caller_token = token_file(os.path.join(state_dir, CALLER_FILE))
        self.pairing_token = token_file(os.path.join(state_dir, PAIRING_FILE))
        self.policy = hp.load(policy_path)
        self.lock, self.log_lock = threading.Lock(), threading.Lock()
        self.link, self.pending, self.next_id, self.since = None, {}, 0, None
        self.stopped, self.known, self.sites = {}, {}, {}   # tab → why it stopped; (tab, frame) → {ref: field}; (tab, frame) → url
        self.users = set()   # the stopped tabs that are HIS (Q-1328-11): only his Resume lifts them, never a caller's release
        self.on_dock = None   # the docked websites' listener (aos/dock.py): the extension's dock.* events

    # ---- the callers' side -------------------------------------------------------------------------------------------
    def caller_ok(self, key):
        return isinstance(key, str) and hmac.compare_digest(key.encode("utf-8"), self.caller_token.encode("utf-8"))

    def origin_ok(self, origin):
        """The extension's own origin only — and once one has paired, only that extension's id (state/hands/extension.origin)."""
        if not isinstance(origin, str) or not origin.startswith(EXT_ORIGIN) or len(origin) > 80:
            return False
        pinned = self._pinned()
        return pinned is None or hmac.compare_digest(origin.encode("utf-8"), pinned.encode("utf-8"))

    def _pinned(self):
        try:
            with open(os.path.join(self.dir, ORIGIN_FILE), encoding="utf-8") as fh:
                return fh.read().strip() or None
        except OSError:
            return None

    def _pin(self, origin):
        if self._pinned() is None:
            fd = os.open(os.path.join(self.dir, ORIGIN_FILE), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(origin + "\n")
            self._log({"event": "extension pinned"})

    def connected(self):
        return self.link is not None

    def loaded_version(self):
        """(paired, version): the paired afos-hands' own version from its hello — None from a copy older than 0.12, which
        did not say it (CFG-1443: the page names an older copy than ships)."""
        with self.lock:
            link = self.link
        return (link is not None, link.version if link is not None else None)

    def status(self):
        with self.lock:
            return {"extension": self.link is not None, "stopped": sorted(self.stopped)}

    def page_ok(self, headers, port, origins=None):
        """POST /api/hands/resume came from the AFOS page itself: its own Origin (required — a browser always sends it on a
        POST), not cross-site by Sec-Fetch-Site, and not a caller (its key opens nothing here) → None, else why not.
        `origins`: the server's table (aos/origins.py, CFG-1302 S1); without it the loopback triple on the port."""
        origin = headers.get("Origin")
        allowed = tuple(origins.origins) if origins is not None else (f"http://127.0.0.1:{port}", f"http://localhost:{port}", f"http://[::1]:{port}")
        if origin not in allowed:
            return "the AFOS page's own origin only"
        if (headers.get("Sec-Fetch-Site") or "same-origin") != "same-origin":
            return "the AFOS page's own origin only"
        if headers.get("X-Hands-Key") is not None or headers.get("Authorization") is not None:
            return "a caller cannot resume: only his own Resume click"
        return None

    def _mark_stopped(self, tab, reason, user=False):
        """The extension's event and the fill's own answer both report a stop — one log line, and one more when it becomes
        his (his press in a tab the page had stopped: the page's reason stands, the stop is his). His stop: only his Resume."""
        reason = reason if isinstance(reason, str) and 0 < len(reason) <= 120 else USER_STOP
        user = user is True or reason == USER_STOP
        with self.lock:
            new, became = tab not in self.stopped, user and tab not in self.users
            if new:
                self.stopped[tab] = reason   # the first reason stands
            if user:
                self.users.add(tab)          # his stays his
            why, his = self.stopped[tab], tab in self.users
        if new or became:
            self._log({"event": "stopped", "tab": tab, "why": why, **({"user": True} if his else {})})

    def stops(self):
        """The stopped tabs, for the AFOS page's red marks (GET /api/dock)."""
        with self.lock:
            return sorted(self.stopped)

    def resume(self, tab):
        """His Resume clicked in AFOS (POST /api/hands/resume — the server checked it came from the AFOS page): the
        extension has the last word, then the stop goes and is logged. Never a caller's door (not in COMMANDS)."""
        with self.lock:
            stopped = tab in self.stopped
        if not stopped:
            return {"ok": False, "error": NOT_STOPPED}
        r = self._send({"cmd": "resume", "tab": tab})
        if r.get("ok") is not True:
            self._log({"event": "resume refused", "tab": tab})
            return {"ok": False, "error": str(r.get("error") or "the browser did not resume it")[:200]}
        self._lift(tab, "afos")
        return {"ok": True}

    def _lift(self, tab, by):
        with self.lock:
            self.stopped.pop(tab, None)
            self.users.discard(tab)
        self._log({"event": "resumed", "tab": tab, "by": by})

    def extra_never(self):
        return hp.extra_never_stored(os.path.join(self.dir, NEVER_FILE))   # read fresh: the user edits it by hand

    def call(self, body):
        """A caller's command → (status, answer). The policy is applied before the browser sees it and after it answers."""
        if not isinstance(body, dict) or body.get("cmd") not in COMMANDS:
            return 400, {"error": "unknown command"}
        run = {"tabs": self._tabs, "open": self._open, "form.read": self._read, "form.fill": self._fill,
               "highlight": self._highlight, "release": self._release}[body["cmd"]]
        return 200, run(body)

    def open(self, url):
        """The paired browser opens the address in a new tab that counts as AFOS's (the Website widget's ↗ uses this)."""
        return self._open({"url": url})

    def log(self, rec):
        """A line of the docked browser's own in the take-over log (aos/dock.py: "dock-geom", numbers only)."""
        self._log(rec)

    def relay(self, body):
        """A docked website's verb (aos/dock.py, CFG-1328 Q-1328-9) to the paired extension: dock.* only — the page's door
        (POST /api/dock), never the callers' (/api/hands/call keeps its six commands)."""
        if not isinstance(body, dict) or not str(body.get("cmd", "")).startswith("dock."):
            return {"ok": False, "error": "unknown command"}
        return self._send(body)

    def _tabs(self, body):
        return self._send({"cmd": "tabs"})

    def _open(self, body):
        url = body.get("url")
        if not websites.valid_url(url):
            return {"ok": False, "error": "an http(s) address, please"}
        r = self._send({"cmd": "open", "url": url})
        self._log({"cmd": "open", "site": site_of(url), "ok": r.get("ok") is True, "tab": r.get("tab")})
        return r

    def _read(self, body):
        tab = body.get("tab")
        if not isinstance(tab, int):
            return {"ok": False, "error": "a tab id, please"}
        r = self._send({"cmd": "form.read", "tab": tab})
        if r.get("ok") is not True:
            self._log({"cmd": "form.read", "tab": tab, "ok": False})
            return r
        frames = hp.redact(r.get("frames"), self.policy, self.extra_never())
        with self.lock:
            for fr in frames:
                self.known[(tab, fr["frame"])] = {f["ref"]: f for f in fr["fields"] if isinstance(f.get("ref"), str)}
                self.sites[(tab, fr["frame"])] = fr["url"]
        self._log({"cmd": "form.read", "tab": tab, "site": site_of(frames[0]["url"]) if frames else "", "frames": len(frames), "ok": True})
        return {"ok": True, "frames": frames}

    def _fill(self, body):
        tab, frame = body.get("tab"), body.get("frame", 0)
        if not isinstance(tab, int) or not isinstance(frame, int):
            return {"ok": False, "error": "a tab id and a frame id, please"}
        who = body.get("who") if isinstance(body.get("who"), str) and 0 < len(body["who"]) <= 40 else "Coordinator"
        pace = body.get("pace")
        pace = int(pace) if isinstance(pace, (int, float)) and not isinstance(pace, bool) and 0 <= pace <= PACE_MAX else PACE_DEFAULT
        with self.lock:
            stopped, known, site = self.stopped.get(tab), self.known.get((tab, frame)), site_of(self.sites.get((tab, frame)))
            his = tab in self.users
        if stopped or known is None:
            self._log({"cmd": "form.fill", "tab": tab, "frame": frame, "site": site, "who": who, "ok": False})
            return {"ok": False, "error": stop_error(stopped, his) if stopped else READ_FIRST}
        ok, refused = hp.screen_fill(body.get("fields"), known)
        r = self._send({"cmd": "form.fill", "tab": tab, "frame": frame, "fields": ok, "who": who, "pace": pace}) if ok else \
            {"ok": True, "filled": [], "kept": [], "refused": [], "stopped": False}
        if r.get("ok") is True:
            reason = r.get("reason") if isinstance(r.get("reason"), str) and r.get("reason") else USER_STOP
            filled = r.get("filled") if isinstance(r.get("filled"), list) else []
            landed = r.get("landed") if isinstance(r.get("landed"), dict) else {}
            r = {"ok": True, "filled": filled, "landed": {k: v for k, v in landed.items() if k in filled and isinstance(v, bool)},
                 "kept": r.get("kept") if isinstance(r.get("kept"), list) else [],
                 "refused": (r.get("refused") if isinstance(r.get("refused"), list) else []) + refused, "stopped": bool(r.get("stopped")),
                 **({"reason": reason[:120]} if r.get("stopped") else {})}
            if r["stopped"]:
                self._mark_stopped(tab, reason)
        elif isinstance(r.get("error"), str) and r.get("stopped") is True:   # the page left during the fill; stopped before it
            self._mark_stopped(tab, r.get("reason") if isinstance(r.get("reason"), str) and r.get("reason") else r["error"],
                               user=r.get("user") is True)
            r = {"ok": False, "error": stop_error(*self._stop_of(tab)), "stopped": True}
        self._log({"cmd": "form.fill", "tab": tab, "frame": frame, "site": site, "who": who, "ok": r.get("ok") is True,
                   "filled": len(r.get("filled") or []), "kept": len(r.get("kept") or []), "refused": len(r.get("refused") or []),
                   "stopped": bool(r.get("stopped"))})
        return r

    def _highlight(self, body):
        tab, frame, ref = body.get("tab"), body.get("frame", 0), body.get("ref")
        if not isinstance(tab, int) or not isinstance(frame, int) or not isinstance(ref, str):
            return {"ok": False, "error": "a tab id, a frame id and a field ref, please"}
        with self.lock:
            field = (self.known.get((tab, frame)) or {}).get(ref)
        if field is None:
            return {"ok": False, "error": READ_FIRST}
        if field.get("secret"):
            return {"ok": False, "error": hp.WHY_SECRET}
        ms = body.get("ms")
        ms = int(ms) if isinstance(ms, (int, float)) and not isinstance(ms, bool) and 0 < ms <= 5000 else HIGHLIGHT_MS
        return self._send({"cmd": "highlight", "tab": tab, "frame": frame, "ref": ref, "ms": ms})

    def _stop_of(self, tab):
        with self.lock:
            return self.stopped.get(tab) or USER_STOP, tab in self.users

    def _release(self, body):
        """The caller ends a take-over (the bar goes, the send block after the settle window) and may end a stop the PAGE
        caused — never his (Q-1328-11): that is refused here, unforwarded, and by the extension again, which also answers
        user=true when he pressed in the tab meanwhile. A stop lifts only when the extension said ok."""
        tab = body.get("tab")
        if not isinstance(tab, int):
            return {"ok": False, "error": "a tab id, please"}
        with self.lock:
            his = tab in self.users
        if his:
            self._log({"cmd": "release", "tab": tab, "ok": False, "user_stop": True})
            return {"ok": False, "error": stop_error(*self._stop_of(tab)), "stopped": True}
        r = self._send({"cmd": "release", "tab": tab})
        if r.get("ok") is True:
            with self.lock:
                if tab not in self.users:   # his stop that came in meanwhile stays
                    self.stopped.pop(tab, None)
        elif r.get("stopped") is True:
            self._mark_stopped(tab, r.get("reason"), user=r.get("user") is True)
            r = {"ok": False, "error": stop_error(*self._stop_of(tab)), "stopped": True}
        self._log({"cmd": "release", "tab": tab, "ok": r.get("ok") is True})
        return r

    def _send(self, body):
        """Forward one command to the paired extension and wait for its answer."""
        with self.lock:
            link = self.link
            if link is None:
                return {"ok": False, "error": NO_EXTENSION}
            self.next_id += 1
            rid, slot = self.next_id, [threading.Event(), None]
            self.pending[rid] = slot
        try:
            link.send({"id": rid, **body})
        except wsock.Closed:
            with self.lock:
                self.pending.pop(rid, None)
            return {"ok": False, "error": NO_EXTENSION}
        answered = slot[0].wait(self.timeout)
        with self.lock:
            self.pending.pop(rid, None)
        if not answered:
            return {"ok": False, "error": NO_ANSWER}
        if not isinstance(slot[1], dict):
            return {"ok": False, "error": "a bad answer from the browser"}
        return {k: v for k, v in slot[1].items() if k != "id"}

    # ---- the extension's side ----------------------------------------------------------------------------------------
    def serve(self, ws, port, origin="", origins=None):
        """Runs on the handler's thread: the pairing, then this link's reader loop until the socket closes."""
        link = self._pair(ws)
        if link is None:
            return
        self._pin(origin)
        self._attach(link, port, origins)
        try:
            self._reader(link)
        finally:
            self._detach(link)

    @staticmethod
    def _message(ws):
        """The next JSON object from the extension, or None for anything else (deep nesting included)."""
        try:
            msg = json.loads(ws.recv_text())
        except BAD_JSON:
            return None
        return msg if isinstance(msg, dict) else None

    def _pair(self, ws):
        try:
            ws.sock.settimeout(HELLO_TIMEOUT)
            hello = self._message(ws)
            nonce = hello.get("nonce") if hello else None
            if not hello or hello.get("type") != "hello" or not isinstance(nonce, str) or not 8 <= len(nonce) <= 128:
                ws.close(CLOSE_BAD_HELLO, "hello expected")
                return None
            mine = secrets.token_hex(16)
            ws.send_json({"type": "welcome", "proof": proof(self.pairing_token, "server:" + nonce), "nonce": mine})
            auth = self._message(ws)
            got = auth.get("proof") if auth and auth.get("type") == "auth" else None
            if not isinstance(got, str) or not hmac.compare_digest(got, proof(self.pairing_token, "client:" + mine)):
                ws.close(CLOSE_TOKEN, "pairing token mismatch")
                self._log({"event": "pairing refused"})
                return None
        except (wsock.Closed, AttributeError, OSError):
            return None
        version = hello.get("version")   # CFG-1443: since afos-hands 0.12 its manifest's version; anything else counts as none
        return Link(ws, version if extcheck.valid_version(version) else None)

    def _attach(self, link, port, origins=None):
        with self.lock:   # the user's stops stay (review finding 6): a reconnect or another copy must not lift his Esc
            old, self.link, self.since = self.link, link, self.clock()
            self.known.clear()
            self.sites.clear()
        if old is not None:
            try:
                old.ws.close(CLOSE_REPLACED, "replaced by a newer connection of the extension")
            except wsock.Closed:
                pass
        link.ws.sock.settimeout(IDLE_TIMEOUT)
        never = sorted(set(self.policy["never_stored"]) | set(self.extra_never()))
        link.send({"type": "ready", "policy": {"never_stored": never, "afos_origins": afos_origins(port, origins)}})
        self._log({"event": "paired", **({"version": link.version} if link.version else {})})

    def _reader(self, link):
        while True:
            try:
                msg = self._message(link.ws)
            except wsock.Closed:
                return
            if msg is None:
                continue
            if "id" in msg:
                with self.lock:
                    slot = self.pending.get(msg["id"])
                if slot:
                    slot[1] = msg
                    slot[0].set()
            elif msg.get("type") == "ping":
                try:
                    link.send({"type": "pong"})
                except wsock.Closed:
                    return
            elif msg.get("type") == "event" and msg.get("event") == "stopped" and isinstance(msg.get("tab"), int):
                self._mark_stopped(msg["tab"], msg.get("reason"), user=msg.get("user") is True)
            elif msg.get("type") == "event" and msg.get("event") == "resumed" and isinstance(msg.get("tab"), int):
                if msg["tab"] in self.stopped:   # his press on the page's banner, checked by the extension (Q-1328-11)
                    self._lift(msg["tab"], "page")
            elif msg.get("type") == "event" and str(msg.get("event", "")).startswith("dock.") and self.on_dock:
                self.on_dock(msg)   # where a docked website's window went (aos/dock.py)

    def _detach(self, link):
        with self.lock:
            if self.link is not link:
                return
            self.link = None
            self.known.clear()
            self.sites.clear()
            for slot in self.pending.values():
                slot[1] = {"ok": False, "error": NO_EXTENSION}
                slot[0].set()
        self._log({"event": "unpaired"})

    def _log(self, rec):
        with self.log_lock:
            with open(os.path.join(self.dir, LOG_FILE), "a", encoding="utf-8") as fh:
                fh.write(json.dumps({"ts": self.clock(), **rec}) + "\n")
