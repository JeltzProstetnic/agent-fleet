"""The passkey gate and the /auth routes of the public listener (CFG-1302 S4, design §4).

Every request on the public listener passes `Public.gate` before the Handler's own routing:
- the hands doors (`/api/hands…`), the caller API and the Windows host actions (server.HOST_ACTIONS) do not exist here: 404,
  with or without a session (design: they "answer only on :8431");
- a POST must carry the public Origin exactly (CSRF; browsers always send it on a POST): 403 otherwise;
- the login assets (`/login`, `/enrol`, their scripts) and the login routes (`/auth/challenge`, `/auth/register`,
  `/auth/login`) need no session;
- everything else needs a valid `__Host-afos` session (aos/auth.py): 401 — the login page for a navigation, JSON otherwise;
- with a session, `/auth/me|logout|lock|enrol-link|credentials|revoke|revoke-session` are answered here;
- a POST names its length (no Transfer-Encoding) within its route's cap — 411 / 413 before a byte is read (INF-259 M3);
- every POST outside the allow-list server.PUBLIC_OPEN_POSTS (`door` → "reauth": typing into a session, starting or
  stopping one, the PC's windows, the settings) needs the session's passkey check within auth.REAUTH, 15 min (the owner's Q-M3C)
  — later 401 with `reverify`, which the page answers with one passkey touch and the request once more (static/pubauth.js);
- every refusal, every session issued and every connection closed unanswered is one journal line (publicsrv.journal:
  address, method, path without its query, status, reason — never a cookie, token or challenge). :8431 never passes here.

Registration: a one-time token (afos-enrol, or a logged-in page's `/auth/enrol-link`) or a session whose passkey check is
within auth.FRESH (5 min; later it is 401 with `reverify`, as is `/auth/enrol-link` — review 2026-12-18 #3: a left-open
session must not become a permanent passkey); the page sends getPublicKey() and getAuthenticatorData() (aos/webauthn.py).
Login: the assertion in the design's order. Both bind their challenge to the `__Host-afos-pre` cookie set with it, and the
challenge table's caps count the PROXY line's client address (429 when its bucket is full). The session's kind — phone or
desktop (Q-1302-8) — is what the page says it is; anything else is a desktop, the stricter rule."""
import mimetypes
import os

from aos import auth, publicsrv, webauthn

LOGIN_GETS = {"/login": "login.html", "/enrol": "login.html", "/login.js": "login.js", "/pubauth.js": "pubauth.js", "/phone.js": "phone.js"}
LOGIN_POSTS = ("/auth/challenge", "/auth/register", "/auth/login")
BODY_MAX = 65536
HSTS = ("Strict-Transport-Security", "max-age=31536000")
REVERIFY = {"error": "unlock AFOS with your passkey again first: adding a device needs a passkey check within the last five minutes",
            "reverify": True}
# INF-259 M3(c), the owner's Q-M3C "Passkey every 15 min" (the review's finding 1): every POST outside server.PUBLIC_OPEN_POSTS —
# typing into a session, starting or stopping one, the PC's windows, every setting — needs a passkey check within
# auth.REAUTH. Same 401 + `reverify` as REVERIFY: one mechanism, and the page (static/pubauth.js) answers it with one
# passkey touch and the request once more.
REAUTH_BODY = {"error": "touch your passkey again: this needs a passkey check within the last 15 minutes", "reverify": True}


class Body(Exception):
    """A request body that cannot be read as the route expects: the HTTP status and the reason."""

    def __init__(self, code, why):
        super().__init__(why)
        self.code, self.why = code, why


class Public:
    def __init__(self, origin, rp_id, store, hidden=(), static=None, open_posts=(), body_caps=None):
        self.origin, self.rp_id, self.auth, self.hidden, self.static = origin, rp_id, store, tuple(hidden), static
        self.open_posts = tuple(open_posts)   # the POSTs a session alone may make (a prefix ends in "/"); the rest: auth.REAUTH
        self.body_caps = dict(body_caps or {})   # path (or prefix ending in "/") → its largest body; every other POST: BODY_MAX
        self.port = None   # the bound port, set by server.make_public

    # ---- the gate ----
    def hidden_path(self, path):
        """A door that answers only on :8431: the exact paths in `hidden`, the hands doors, and every path under a `hidden` entry
        that ends in "/" (a prefix — CFG-1507: /wopi/ and /office/, the embedded office's loopback-only doors)."""
        return path in self.hidden or path == "/api/hands" or path.startswith("/api/hands/") or \
            any(p.endswith("/") and path.startswith(p) for p in self.hidden)

    def door(self, method, path):
        """What the public listener does with a route (INF-259 M3(c), M3(d)): "hidden" — it answers only on :8431 (the hands
        doors, the caller API, the Windows host actions); "open" — a GET, or a POST on the allow-list: the session is enough;
        "reauth" — every other POST, which needs a passkey check within auth.REAUTH (the login and /auth/ routes are judged
        before this)."""
        if self.hidden_path(path):
            return "hidden"
        if method != "POST" or any(path == p or (p.endswith("/") and path.startswith(p)) for p in self.open_posts):
            return "open"
        return "reauth"

    def _length_refusal(self, h, path):
        """A POST's body on :8441 (INF-259 M3): a Content-Length that is a number, no Transfer-Encoding, and no more than its
        route takes — else (status, reason) before any route reads a byte. None when it is fine."""
        if h.headers.get("Transfer-Encoding") is not None:
            return 411, "a Content-Length, please (no Transfer-Encoding)"
        raw = (h.headers.get("Content-Length") or "0").strip()
        if not raw.isdigit() or not raw.isascii():
            return 411, "length required"
        cap = next((c for p, c in self.body_caps.items() if path == p or (p.endswith("/") and path.startswith(p))), BODY_MAX)
        return (413, "too large") if int(raw) > cap else None

    def gate(self, h):
        """True: the Handler goes on with a valid session. False: this answered (an asset, a login route, a refusal).
        `h.route` is the path decoded once by the Handler's guard — the very string do_GET and do_POST route on, so no
        spelling of a hidden door (/api/%68ands, /api/hands%2Fext) passes here and opens there (review 2026-12-18 #1)."""
        path = h.route
        door = self.door(h.command, path)
        if door == "hidden":
            return self._refuse(h, 404, {"error": "not found"})
        if h.command == "POST" and h.headers.get("Origin") != self.origin:
            return self._refuse(h, 403, {"error": "the public origin is required on a POST"})
        if h.command == "POST":
            why = self._length_refusal(h, path)
            if why:
                return self._refuse(h, why[0], {"error": why[1]})
        if h.command == "GET" and path in LOGIN_GETS:
            return self._asset(h, LOGIN_GETS[path])
        if h.command == "POST" and path in LOGIN_POSTS:
            return self._login_route(h, path)
        # a hidden page's alive beat (CFG-1392) is not his activity: it must not keep a desktop session from its 12 h idle re-check
        session = self.auth.session(auth.cookies(h.headers.get("Cookie")).get(auth.SESSION_COOKIE), touch=path != "/api/afos-alive")
        if session is None:
            return self._unauthorized(h)
        if path.startswith("/auth/"):
            return self._session_route(h, path, session)
        if door == "reauth" and not self.auth.fresh(session, auth.REAUTH):   # Q-M3C: the session alone is not enough here
            return self._refuse(h, 401, REAUTH_BODY)
        return True

    def _refuse(self, h, code, body, extra=()):
        h.close_connection = True   # a POST body may be unread
        publicsrv.journal(h.client_address[0], h.command, getattr(h, "route", "?"), code, body.get("error") if isinstance(body, dict) else "")
        h._send(code, body, extra=extra)
        return False

    def _unauthorized(self, h):
        wants_page = h.command == "GET" and (h.headers.get("Sec-Fetch-Mode") == "navigate" or "text/html" in (h.headers.get("Accept") or ""))
        if wants_page and self.static:
            publicsrv.journal(h.client_address[0], h.command, h.route, 401, "sign in (the login page)")
            return self._asset(h, "login.html", code=401)
        return self._refuse(h, 401, {"error": "sign in"})

    def _asset(self, h, name, code=200):
        try:
            with open(os.path.join(self.static, name), "rb") as fh:
                data = fh.read()
        except OSError:
            return self._refuse(h, 404, {"error": "not found"})
        h._send(code, data, mimetypes.guess_type(name)[0] or "application/octet-stream")
        return False

    # ---- bodies, cookies ----
    def _body(self, h, json_only=True):
        try:
            n = int(h.headers.get("Content-Length") or 0)
        except ValueError:
            raise Body(411, "length required")
        if n < 0 or n > BODY_MAX:
            raise Body(413, "too large")
        raw = h.rfile.read(n) if n else b""
        if not json_only:
            return {}
        if not (h.headers.get("Content-Type") or "").startswith("application/json"):
            raise Body(415, "json only")
        import json
        try:
            body = json.loads(raw or b"{}")
        except (ValueError, RecursionError):
            raise Body(400, "bad json")
        if not isinstance(body, dict):
            raise Body(400, "an object, please")
        return body

    def _pre(self, h):
        """The pre-login cookie the challenge is bound to: the request's, or a new one (returned with its Set-Cookie)."""
        pre = auth.cookies(h.headers.get("Cookie")).get(auth.PRE_COOKIE)
        if pre and 20 <= len(pre) <= 64:
            return pre, ()
        import secrets
        pre = secrets.token_urlsafe(32)
        return pre, (("Set-Cookie", auth.set_cookie(auth.PRE_COOKIE, pre, auth.PRE_TTL)),)

    def _session_cookie(self, h):
        return auth.cookies(h.headers.get("Cookie")).get(auth.SESSION_COOKIE)

    # ---- the login routes (no session) ----
    def _login_route(self, h, path):
        try:
            body = self._body(h)
            if path == "/auth/challenge":
                return self._challenge(h, body)
            if path == "/auth/register":
                return self._register(h, body)
            return self._login(h, body)
        except Body as e:
            return self._refuse(h, e.code, {"error": e.why})
        except webauthn.Refused as e:
            return self._refuse(h, 401, {"error": str(e)})

    def _may_register(self, h, body):
        """None when it may: a live enrolment token, or a session whose passkey check is within auth.FRESH (a further passkey
        of the same browser). Else the refusal (status, body): 403 with no right at all, 401 asking for the passkey again."""
        tok = body.get("token")
        if isinstance(tok, str) and tok:
            return None if self.auth.enrol_valid(tok) else (403, {"error": "this enrolment link is used or has expired: ask for a new one"})
        session = self.auth.session(self._session_cookie(h))
        if session is None:
            return (403, {"error": "an enrolment link or a signed-in session is needed to add a passkey"})
        return None if self.auth.fresh(session) else (401, REVERIFY)

    def _challenge(self, h, body):
        flow = body.get("flow")
        if flow not in ("login", "register"):
            return self._refuse(h, 400, {"error": "flow: login or register"})
        if flow == "register":
            why = self._may_register(h, body)
            if why:
                return self._refuse(h, *why)
        pre, cookie = self._pre(h)
        ch = self.auth.challenge(flow, pre, h.client_address[0])
        if ch is None:   # this address's bucket, or the table, is full: nobody else's challenge was dropped for it
            return self._refuse(h, 429, {"error": "too many sign-in attempts from here: try again in two minutes"},
                                extra=cookie + (("Retry-After", str(auth.CHALLENGE_TTL)),))
        if flow == "login":
            answer = {"challenge": ch, "rpId": self.rp_id, "userVerification": "required", "timeout": auth.CHALLENGE_TTL * 1000, "allowCredentials": []}
        else:
            answer = {"challenge": ch, "rp": {"id": self.rp_id, "name": "AFOS"},
                      "user": {"id": self.auth.user_handle(), "name": "afos", "displayName": "AFOS"},
                      "pubKeyCredParams": [{"type": "public-key", "alg": a} for a in (webauthn.ES256, webauthn.EDDSA, webauthn.RS256)],
                      "authenticatorSelection": {"residentKey": "required", "requireResidentKey": True, "userVerification": "required"},
                      "attestation": "none", "timeout": auth.CHALLENGE_TTL * 1000}
        h._send(200, answer, extra=cookie)
        return False

    def _kind(self, body):
        return body.get("kind") if body.get("kind") in auth.KINDS else "desktop"

    def _register(self, h, body):
        why = self._may_register(h, body)
        if why:
            return self._refuse(h, *why)
        pre, _ = self._pre(h)
        rec = webauthn.check_registration(body, lambda ch: self.auth.take_challenge(ch, "register", pre), self.origin, self.rp_id)
        tok = body.get("token")
        if isinstance(tok, str) and tok and not self.auth.enrol_consume(tok):
            return self._refuse(h, 403, {"error": "this enrolment link was just used"})
        label = str(body.get("label") or "")[:80]
        try:
            self.auth.add_credential(rec, label)
        except ValueError:
            return self._refuse(h, 409, {"error": "this passkey is enrolled already"})
        return self._issue(h, rec["id"], self._kind(body), label, {"ok": True, "id": rec["id"]})

    def _login(self, h, body):
        cred_id = body.get("id")
        cred = self.auth.credential(cred_id) if isinstance(cred_id, str) else None
        pre, _ = self._pre(h)
        counter = webauthn.check_assertion(cred, body, lambda ch: self.auth.take_challenge(ch, "login", pre), self.origin, self.rp_id)
        self.auth.touch_credential(cred_id, counter)
        return self._issue(h, cred_id, self._kind(body), cred.get("label", ""), {"ok": True})

    def _issue(self, h, cred_id, kind, label, answer):
        """A fresh session for this credential; the cookie it came with (a locked or expired one) is ended."""
        old = self._session_cookie(h)
        if old:
            self.auth.logout(old)
        tok = self.auth.new_session(cred_id, kind, label)
        publicsrv.journal(h.client_address[0], h.command, h.route, 200, f"session issued ({kind})")
        h._send(200, dict(answer, kind=kind), extra=(("Set-Cookie", auth.set_cookie(auth.SESSION_COOKIE, tok, auth.MAX_AGE)),
                                                      ("Set-Cookie", auth.clear_cookie(auth.PRE_COOKIE))))
        return False

    # ---- the session routes ----
    def _session_route(self, h, path, session):
        try:
            if h.command == "GET":
                return self._session_get(h, path, session)
            body = self._body(h, json_only=path != "/auth/lock")
        except Body as e:
            return self._refuse(h, e.code, {"error": e.why})
        tok = self._session_cookie(h)
        if path == "/auth/logout":
            self.auth.logout(tok)
            h._send(200, {"ok": True}, extra=(("Set-Cookie", auth.clear_cookie(auth.SESSION_COOKIE)),))
        elif path == "/auth/lock":   # the phone went behind another app (Q-1302-8): nothing answers until the fingerprint again
            h._send(200, {"ok": self.auth.lock(tok)})
        elif path == "/auth/enrol-link":   # a further device: a one-time link to open there — the passkey checked within FRESH
            if not self.auth.fresh(session):
                return self._refuse(h, 401, REVERIFY)
            tok2 = self.auth.enrol_token(str(body.get("label") or "")[:80])
            h._send(200, {"url": f"{self.origin}/enrol#t={tok2}", "expires_in": auth.ENROL_TTL})
        elif path == "/auth/revoke":
            ok = isinstance(body.get("id"), str) and self.auth.revoke(body["id"])
            h._send(200 if ok else 404, {"ok": bool(ok)})
        elif path == "/auth/revoke-session":
            n = self.auth.revoke_session(body.get("id"))
            h._send(200 if n else 404, {"ok": bool(n), "ended": n})
        else:
            return self._refuse(h, 404, {"error": "not found"})
        return False

    def _session_get(self, h, path, session):
        if path == "/auth/me":
            h._send(200, {"public": True, "kind": session["kind"], "label": session.get("label", ""), "cred": session["cred"],
                          "since": session["created"], "ip": h.client_address[0], "rp_id": self.rp_id})
        elif path == "/auth/credentials":
            h._send(200, {"credentials": self.auth.credentials(), "sessions": self.auth.sessions()})
        else:
            return self._refuse(h, 404, {"error": "not found"})
        return False
