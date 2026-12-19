"""The hands broker (CFG-1328 slice 1, UN-131 / UN-027 / UN-012): the AFOS server's end of the afos-hands extension, and
the one door the fleet's callers use to fill a form in a tab AFOS opened while the user watches.

Two kinds of token, all 0600 files under <state>/hands/, created on first start and kept (a restart keeps the extensions paired):
- browsers/<id>/pairing.token — one per browser (CFG-1302 S3, design §2.4): `pc`, the PC's Chrome (window mode: it docks a
  window per website, aos/dock.py), and `z8`, the Z8's screenless browser (viewer mode: one screen, its tabs, aos/viewer.py).
  Pasted once into the extension's options page (or set by the Z8 image's managed policy). Never sent: both sides prove it by
  HMAC over the other's nonce (hello → welcome(proof, nonce) → auth(proof) → ready), so a stranger server and a stranger
  extension both fail, and the door opens for the extension's own origin (chrome-extension://) only — pinned per browser in
  browsers/<id>/extension.origin. The extension names its browser in the door's query (/api/hands?browser=z8); none named is the
  PC's (a 0.13 extension). S1's single `pairing.token` + `extension.origin` are moved to browsers/pc/ at the first start.
- caller.token — the fleet's (tools/hands.py, a session). X-Hands-Key on /api/hands/call and /api/hands/status. A caller names
  the browser it means (`browser` in the body); unnamed, the Z8 browser once it is paired, else the one browser there is.
Commands: tabs · open · form.read · form.fill · highlight · release (the callers'); dock.* (the page's docked websites,
aos/dock.py, and the viewer's tabs, aos/viewer.py — relayed only, never through the callers' door). The policy (aos/handspolicy.py)
runs here again on everything the browser answers and on everything a caller asks: a form.read never carries any field value
(review round 3: `filled: true|false` only; a fill answers `landed: {ref: true|false}`, never what landed), a secret or unknown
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
take-over is a line in <state>/hands/log.jsonl (UN-110 style: counts and sites, never a value); a line of the Z8 browser's
carries `browser: "z8"`, the PC's read as they always did. A tab id names a tab of ONE browser: the two browsers' ids collide,
so every stop, read and site is kept per browser."""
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
BROWSERS_DIR = "browsers"          # CFG-1302 S3: browsers/<id>/{pairing.token, extension.origin}
BROWSERS = ("pc", "z8")
PC, Z8 = BROWSERS
MODES = {PC: "window", Z8: "viewer"}   # what the extension does with dock.* there (design §2.3)
EXT_ORIGIN = "chrome-extension://"
HELLO_TIMEOUT, IDLE_TIMEOUT = 8.0, 120.0
CLOSE_BAD_HELLO, CLOSE_TOKEN, CLOSE_REPLACED = 4400, 4401, 4409
NO_EXTENSION = "no browser paired: the AFOS hands extension is not connected"
NO_Z8 = "the Z8 browser is not paired: its AFOS hands extension is not connected"
NO_BROWSER = {PC: NO_EXTENSION, Z8: NO_Z8}
UNKNOWN_BROWSER = "unknown browser"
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


def browser_of(value, default=PC):
    """A browser id as a caller, the page or the extension's door names it — None for anything that is not one of ours.
    Absent (None or "") means `default`."""
    if value is None or value == "":
        return default
    return value if value in BROWSERS else None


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
    def __init__(self, ws, version=None, browser=PC):
        self.ws = ws
        self.version = version   # what the extension's manifest says, from its hello (afos-hands 0.12 on); None before
        self.browser = browser   # which of the two browsers this extension runs in (CFG-1302 S3)

    def send(self, obj):
        self.ws.send_json(obj)


class Hands:
    def __init__(self, state_dir, policy_path, clock=time.time, timeout=25.0):
        os.makedirs(state_dir, exist_ok=True)
        self.dir, self.policy_path, self.clock, self.timeout = state_dir, policy_path, clock, timeout
        self.caller_token = token_file(os.path.join(state_dir, CALLER_FILE))
        self._migrate_single()
        self.pairing_tokens = {b: token_file(os.path.join(self._bdir(b), PAIRING_FILE)) for b in BROWSERS}
        self.pairing_token = self.pairing_tokens[PC]   # the PC's, as before S3 (tools/hands.py pair, the options page)
        self.policy = hp.load(policy_path)
        self.lock, self.log_lock = threading.Lock(), threading.Lock()
        self.links, self.pending, self.next_id, self.since = {}, {}, 0, None   # since: when the PC's extension paired (aos/dock.py)
        # per browser — (browser, tab) → why it stopped; (browser, tab, frame) → {ref: field}; (browser, tab, frame) → url
        self.stopped, self.known, self.sites = {}, {}, {}
        self.users = set()   # the stopped (browser, tab)s that are HIS (Q-1328-11): only his Resume lifts them, never a caller's release
        self.on_dock = None     # the docked websites' listener (aos/dock.py): the PC extension's dock.* events
        self.on_viewer = None   # the viewer's listener (aos/viewer.py): the Z8 browser's dock.* events

    # ---- the browsers' files ---------------------------------------------------------------------------------------------
    def _bdir(self, browser):
        d = os.path.join(self.dir, BROWSERS_DIR, browser)
        os.makedirs(d, mode=0o700, exist_ok=True)
        try:
            os.chmod(d, 0o700)
        except OSError:
            pass
        return d

    def _migrate_single(self):
        """S1's one pairing.token + extension.origin in <state>/hands/ become the PC's, under browsers/pc/ (design §3) — moved,
        once, only where nothing is there yet; afos-migrate.sh does the same on the Z8."""
        for name in (PAIRING_FILE, ORIGIN_FILE):
            old = os.path.join(self.dir, name)
            if not os.path.isfile(old):
                continue
            new = os.path.join(self._bdir(PC), name)
            if os.path.exists(new):
                continue
            try:
                os.replace(old, new)
                os.chmod(new, 0o600)
            except OSError:
                pass

    # ---- the callers' side -------------------------------------------------------------------------------------------
    def caller_ok(self, key):
        return isinstance(key, str) and hmac.compare_digest(key.encode("utf-8"), self.caller_token.encode("utf-8"))

    def origin_ok(self, origin, browser=PC):
        """The extension's own origin only — and once one has paired as that browser, only that extension's id
        (state/hands/browsers/<id>/extension.origin)."""
        if not isinstance(origin, str) or not origin.startswith(EXT_ORIGIN) or len(origin) > 80:
            return False
        if browser not in BROWSERS:
            return False
        pinned = self._pinned(browser)
        return pinned is None or hmac.compare_digest(origin.encode("utf-8"), pinned.encode("utf-8"))

    def _pinned(self, browser):
        try:
            with open(os.path.join(self.dir, BROWSERS_DIR, browser, ORIGIN_FILE), encoding="utf-8") as fh:
                return fh.read().strip() or None
        except OSError:
            return None

    def _pin(self, browser, origin):
        if self._pinned(browser) is None:
            fd = os.open(os.path.join(self._bdir(browser), ORIGIN_FILE), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(origin + "\n")
            self._log({"event": "extension pinned"}, browser)

    def connected(self, browser=PC):
        """Is that browser's extension paired — the PC's Chrome unless named (what every docked-window caller means)."""
        with self.lock:
            return browser in self.links

    def paired(self):
        """The browsers whose extension is paired now."""
        with self.lock:
            return set(self.links)

    def default_browser(self):
        """The browser a caller means when it names none: the Z8 browser once it is paired (design §2.4), else the one there
        is — the PC's, as before S3 — else the PC's (its refusal says no browser is paired)."""
        with self.lock:
            links = set(self.links)
        if Z8 in links:
            return Z8
        return PC

    def loaded_version(self):
        """(paired, version): the paired afos-hands' own version from its hello — None from a copy older than 0.12, which
        did not say it (CFG-1443: the page names an older copy than ships). The PC's Chrome: its copy is the one he loads."""
        with self.lock:
            link = self.links.get(PC)
        return (link is not None, link.version if link is not None else None)

    def status(self):
        with self.lock:
            return {"extension": bool(self.links), "browsers": sorted(self.links), "stopped": self._stops(PC), "z8_stopped": self._stops(Z8)}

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

    def _mark_stopped(self, browser, tab, reason, user=False):
        """The extension's event and the fill's own answer both report a stop — one log line, and one more when it becomes
        his (his press in a tab the page had stopped: the page's reason stands, the stop is his). His stop: only his Resume."""
        reason = reason if isinstance(reason, str) and 0 < len(reason) <= 120 else USER_STOP
        user = user is True or reason == USER_STOP
        key = (browser, tab)
        with self.lock:
            new, became = key not in self.stopped, user and key not in self.users
            if new:
                self.stopped[key] = reason   # the first reason stands
            if user:
                self.users.add(key)          # his stays his
            why, his = self.stopped[key], key in self.users
        if new or became:
            self._log({"event": "stopped", "tab": tab, "why": why, **({"user": True} if his else {})}, browser)

    def _stops(self, browser):
        return sorted(tab for b, tab in self.stopped if b == browser)

    def stops(self, browser=PC):
        """That browser's stopped tabs, for the AFOS page's red marks (GET /api/dock)."""
        with self.lock:
            return self._stops(browser)

    def resume(self, tab, browser=PC):
        """His Resume clicked in AFOS (POST /api/hands/resume — the server checked it came from the AFOS page): the
        extension has the last word, then the stop goes and is logged. Never a caller's door (not in COMMANDS)."""
        if browser not in BROWSERS:
            return {"ok": False, "error": UNKNOWN_BROWSER}
        with self.lock:
            stopped = (browser, tab) in self.stopped
        if not stopped:
            return {"ok": False, "error": NOT_STOPPED}
        r = self._send({"cmd": "resume", "tab": tab}, browser)
        if r.get("ok") is not True:
            self._log({"event": "resume refused", "tab": tab}, browser)
            return {"ok": False, "error": str(r.get("error") or "the browser did not resume it")[:200]}
        self._lift(browser, tab, "afos")
        return {"ok": True}

    def _lift(self, browser, tab, by):
        with self.lock:
            self.stopped.pop((browser, tab), None)
            self.users.discard((browser, tab))
        self._log({"event": "resumed", "tab": tab, "by": by}, browser)

    def extra_never(self):
        return hp.extra_never_stored(os.path.join(self.dir, NEVER_FILE))   # read fresh: the user edits it by hand

    def call(self, body):
        """A caller's command → (status, answer). The policy is applied before the browser sees it and after it answers.
        `browser` names the browser (design §2.4); none: default_browser()."""
        if not isinstance(body, dict) or body.get("cmd") not in COMMANDS:
            return 400, {"error": "unknown command"}
        named = body.get("browser")
        browser = self.default_browser() if named in (None, "") else browser_of(named)
        if browser is None:
            return 400, {"error": UNKNOWN_BROWSER}
        run = {"tabs": self._tabs, "open": self._open, "form.read": self._read, "form.fill": self._fill,
               "highlight": self._highlight, "release": self._release}[body["cmd"]]
        return 200, run(body, browser)

    def open(self, url, browser=None):
        """The paired browser opens the address in a new tab that counts as AFOS's (the Website widget's ↗ uses this). browser:
        the one named; none: the PC's Chrome while it is paired (his ↗ means his Chrome), else the default."""
        if browser is None:
            browser = PC if self.connected(PC) else self.default_browser()
        if browser not in BROWSERS:
            return {"ok": False, "error": UNKNOWN_BROWSER}
        return self._open({"url": url}, browser)

    def log(self, rec):
        """A line of the docked browser's own in the take-over log (aos/dock.py: "dock-geom", numbers only)."""
        self._log(rec)

    def relay(self, body, browser=PC):
        """A docked website's verb (aos/dock.py, CFG-1328 Q-1328-9) or the viewer's (aos/viewer.py) to that browser's extension:
        dock.* only — the page's door (POST /api/dock), never the callers' (/api/hands/call keeps its six commands)."""
        if not isinstance(body, dict) or not str(body.get("cmd", "")).startswith("dock."):
            return {"ok": False, "error": "unknown command"}
        if browser not in BROWSERS:
            return {"ok": False, "error": UNKNOWN_BROWSER}
        return self._send(body, browser)

    def _tabs(self, body, browser):
        return self._send({"cmd": "tabs"}, browser)

    def _open(self, body, browser):
        url = body.get("url")
        if not websites.valid_url(url):
            return {"ok": False, "error": "an http(s) address, please"}
        r = self._send({"cmd": "open", "url": url}, browser)
        self._log({"cmd": "open", "site": site_of(url), "ok": r.get("ok") is True, "tab": r.get("tab")}, browser)
        return r

    def _read(self, body, browser):
        tab = body.get("tab")
        if not isinstance(tab, int):
            return {"ok": False, "error": "a tab id, please"}
        r = self._send({"cmd": "form.read", "tab": tab}, browser)
        if r.get("ok") is not True:
            self._log({"cmd": "form.read", "tab": tab, "ok": False}, browser)
            return r
        frames = hp.redact(r.get("frames"), self.policy, self.extra_never())
        with self.lock:
            for fr in frames:
                self.known[(browser, tab, fr["frame"])] = {f["ref"]: f for f in fr["fields"] if isinstance(f.get("ref"), str)}
                self.sites[(browser, tab, fr["frame"])] = fr["url"]
        self._log({"cmd": "form.read", "tab": tab, "site": site_of(frames[0]["url"]) if frames else "", "frames": len(frames), "ok": True}, browser)
        return {"ok": True, "frames": frames}

    def _fill(self, body, browser):
        tab, frame = body.get("tab"), body.get("frame", 0)
        if not isinstance(tab, int) or not isinstance(frame, int):
            return {"ok": False, "error": "a tab id and a frame id, please"}
        who = body.get("who") if isinstance(body.get("who"), str) and 0 < len(body["who"]) <= 40 else "Coordinator"
        pace = body.get("pace")
        pace = int(pace) if isinstance(pace, (int, float)) and not isinstance(pace, bool) and 0 <= pace <= PACE_MAX else PACE_DEFAULT
        with self.lock:
            stopped, known, site = self.stopped.get((browser, tab)), self.known.get((browser, tab, frame)), site_of(self.sites.get((browser, tab, frame)))
            his = (browser, tab) in self.users
        if stopped or known is None:
            self._log({"cmd": "form.fill", "tab": tab, "frame": frame, "site": site, "who": who, "ok": False}, browser)
            return {"ok": False, "error": stop_error(stopped, his) if stopped else READ_FIRST}
        ok, refused = hp.screen_fill(body.get("fields"), known)
        r = self._send({"cmd": "form.fill", "tab": tab, "frame": frame, "fields": ok, "who": who, "pace": pace}, browser) if ok else \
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
                self._mark_stopped(browser, tab, reason)
        elif isinstance(r.get("error"), str) and r.get("stopped") is True:   # the page left during the fill; stopped before it
            self._mark_stopped(browser, tab, r.get("reason") if isinstance(r.get("reason"), str) and r.get("reason") else r["error"],
                               user=r.get("user") is True)
            r = {"ok": False, "error": stop_error(*self._stop_of(browser, tab)), "stopped": True}
        self._log({"cmd": "form.fill", "tab": tab, "frame": frame, "site": site, "who": who, "ok": r.get("ok") is True,
                   "filled": len(r.get("filled") or []), "kept": len(r.get("kept") or []), "refused": len(r.get("refused") or []),
                   "stopped": bool(r.get("stopped"))}, browser)
        return r

    def _highlight(self, body, browser):
        tab, frame, ref = body.get("tab"), body.get("frame", 0), body.get("ref")
        if not isinstance(tab, int) or not isinstance(frame, int) or not isinstance(ref, str):
            return {"ok": False, "error": "a tab id, a frame id and a field ref, please"}
        with self.lock:
            field = (self.known.get((browser, tab, frame)) or {}).get(ref)
        if field is None:
            return {"ok": False, "error": READ_FIRST}
        if field.get("secret"):
            return {"ok": False, "error": hp.WHY_SECRET}
        ms = body.get("ms")
        ms = int(ms) if isinstance(ms, (int, float)) and not isinstance(ms, bool) and 0 < ms <= 5000 else HIGHLIGHT_MS
        return self._send({"cmd": "highlight", "tab": tab, "frame": frame, "ref": ref, "ms": ms}, browser)

    def _stop_of(self, browser, tab):
        with self.lock:
            return self.stopped.get((browser, tab)) or USER_STOP, (browser, tab) in self.users

    def _release(self, body, browser):
        """The caller ends a take-over (the bar goes, the send block after the settle window) and may end a stop the PAGE
        caused — never his (Q-1328-11): that is refused here, unforwarded, and by the extension again, which also answers
        user=true when he pressed in the tab meanwhile. A stop lifts only when the extension said ok."""
        tab = body.get("tab")
        if not isinstance(tab, int):
            return {"ok": False, "error": "a tab id, please"}
        with self.lock:
            his = (browser, tab) in self.users
        if his:
            self._log({"cmd": "release", "tab": tab, "ok": False, "user_stop": True}, browser)
            return {"ok": False, "error": stop_error(*self._stop_of(browser, tab)), "stopped": True}
        r = self._send({"cmd": "release", "tab": tab}, browser)
        if r.get("ok") is True:
            with self.lock:
                if (browser, tab) not in self.users:   # his stop that came in meanwhile stays
                    self.stopped.pop((browser, tab), None)
        elif r.get("stopped") is True:
            self._mark_stopped(browser, tab, r.get("reason"), user=r.get("user") is True)
            r = {"ok": False, "error": stop_error(*self._stop_of(browser, tab)), "stopped": True}
        self._log({"cmd": "release", "tab": tab, "ok": r.get("ok") is True}, browser)
        return r

    def _send(self, body, browser=PC):
        """Forward one command to that browser's paired extension and wait for its answer."""
        with self.lock:
            link = self.links.get(browser)
            if link is None:
                return {"ok": False, "error": NO_BROWSER.get(browser, UNKNOWN_BROWSER)}
            self.next_id += 1
            rid, slot = self.next_id, [threading.Event(), None, browser]
            self.pending[rid] = slot
        try:
            link.send({"id": rid, **body})
        except wsock.Closed:
            with self.lock:
                self.pending.pop(rid, None)
            return {"ok": False, "error": NO_BROWSER[browser]}
        answered = slot[0].wait(self.timeout)
        with self.lock:
            self.pending.pop(rid, None)
        if not answered:
            return {"ok": False, "error": NO_ANSWER}
        if not isinstance(slot[1], dict):
            return {"ok": False, "error": "a bad answer from the browser"}
        return {k: v for k, v in slot[1].items() if k != "id"}

    # ---- the extension's side ----------------------------------------------------------------------------------------
    def serve(self, ws, port, origin="", origins=None, browser=PC):
        """Runs on the handler's thread: the pairing (with that browser's token), then this link's reader loop until the
        socket closes. The server checked the origin against that browser's pin before the upgrade (origin_ok)."""
        if browser not in BROWSERS:
            ws.close(CLOSE_BAD_HELLO, UNKNOWN_BROWSER)
            return
        link = self._pair(ws, browser)
        if link is None:
            return
        self._pin(browser, origin)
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

    def _pair(self, ws, browser=PC):
        token = self.pairing_tokens[browser]
        try:
            ws.sock.settimeout(HELLO_TIMEOUT)
            hello = self._message(ws)
            nonce = hello.get("nonce") if hello else None
            if not hello or hello.get("type") != "hello" or not isinstance(nonce, str) or not 8 <= len(nonce) <= 128:
                ws.close(CLOSE_BAD_HELLO, "hello expected")
                return None
            mine = secrets.token_hex(16)
            ws.send_json({"type": "welcome", "proof": proof(token, "server:" + nonce), "nonce": mine})
            auth = self._message(ws)
            got = auth.get("proof") if auth and auth.get("type") == "auth" else None
            if not isinstance(got, str) or not hmac.compare_digest(got, proof(token, "client:" + mine)):
                ws.close(CLOSE_TOKEN, "pairing token mismatch")
                self._log({"event": "pairing refused"}, browser)
                return None
        except (wsock.Closed, AttributeError, OSError):
            return None
        version = hello.get("version")   # CFG-1443: since afos-hands 0.12 its manifest's version; anything else counts as none
        return Link(ws, version if extcheck.valid_version(version) else None, browser)

    def _attach(self, link, port, origins=None):
        b = link.browser
        with self.lock:   # the user's stops stay (review finding 6): a reconnect or another copy must not lift his Esc
            old, self.links[b] = self.links.get(b), link
            if b == PC:
                self.since = self.clock()
            self._forget_browser(b)
        if old is not None:
            try:
                old.ws.close(CLOSE_REPLACED, "replaced by a newer connection of the extension")
            except wsock.Closed:
                pass
        link.ws.sock.settimeout(IDLE_TIMEOUT)
        never = sorted(set(self.policy["never_stored"]) | set(self.extra_never()))
        link.send({"type": "ready", "policy": {"never_stored": never, "afos_origins": afos_origins(port, origins)}, "mode": MODES[b], "browser": b})
        self._log({"event": "paired", **({"version": link.version} if link.version else {})}, b)

    def _forget_browser(self, browser):
        """(under self.lock) what a new or lost link of that browser leaves behind: the forms read there; never the stops."""
        for d in (self.known, self.sites):
            for k in [k for k in d if k[0] == browser]:
                del d[k]

    def _reader(self, link):
        b = link.browser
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
                if slot and slot[2] == b:
                    slot[1] = msg
                    slot[0].set()
            elif msg.get("type") == "ping":
                try:
                    link.send({"type": "pong"})
                except wsock.Closed:
                    return
            elif msg.get("type") == "event" and msg.get("event") == "stopped" and isinstance(msg.get("tab"), int):
                self._mark_stopped(b, msg["tab"], msg.get("reason"), user=msg.get("user") is True)
            elif msg.get("type") == "event" and msg.get("event") == "resumed" and isinstance(msg.get("tab"), int):
                if (b, msg["tab"]) in self.stopped:   # his press on the page's banner, checked by the extension (Q-1328-11)
                    self._lift(b, msg["tab"], "page")
            elif msg.get("type") == "event" and str(msg.get("event", "")).startswith("dock."):
                fn = self.on_dock if b == PC else self.on_viewer   # where a docked window went (aos/dock.py) / the viewer's tabs (aos/viewer.py)
                if fn:
                    fn(msg)

    def _detach(self, link):
        b = link.browser
        with self.lock:
            if self.links.get(b) is not link:
                return
            del self.links[b]
            self._forget_browser(b)
            for slot in self.pending.values():
                if slot[2] == b:
                    slot[1] = {"ok": False, "error": NO_BROWSER[b]}
                    slot[0].set()
        self._log({"event": "unpaired"}, b)

    def _log(self, rec, browser=PC):
        with self.log_lock:
            with open(os.path.join(self.dir, LOG_FILE), "a", encoding="utf-8") as fh:
                fh.write(json.dumps({"ts": self.clock(), **rec, **({"browser": browser} if browser != PC else {})}) + "\n")
