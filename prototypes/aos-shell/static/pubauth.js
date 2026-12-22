"use strict";
// AFOS behind the passkey (CFG-1302 S4, design §4, Q-1302-8) — the page's part, in two halves.
// The pure half (`Pubauth`, tested by node in tests/pubauth.test.mjs): base64url for the WebAuthn byte fields, the
// publicKey options built from the server's /auth/challenge answer, the request bodies made from a PublicKeyCredential
// (registration: getPublicKey() + getAuthenticatorData(), so the server parses no CBOR), the device kind (a phone by
// phone.js's verdict, else a desktop — the stricter rule), and the visibility rule: a PHONE locks its session when AFOS
// goes behind another app and asks the fingerprint when it comes back ("like for a banking app"); a desktop does nothing
// here — its 12 h idle re-check is the server's.
// The runtime half runs on the AFOS page only (not the login page, which is login.js): it asks /auth/me once; on the plain
// :8431 the answer is {public: false} and nothing else happens. Behind the public listener it locks on visibilitychange,
// turns every 401 the page gets into the lock screen with the passkey prompt, and sends a page without a session to /login.
const Pubauth = (() => {
  const ALGS = [-7, -8, -257];   // ES256, EdDSA, RS256 — what the server verifies
  const bytes = (buf) => (buf instanceof Uint8Array ? buf : new Uint8Array(buf instanceof ArrayBuffer ? buf : buf.buffer || buf));
  function b64(buf) { let s = ""; for (const x of bytes(buf)) s += String.fromCharCode(x); return btoa(s); }
  const b64u = (buf) => b64(buf).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  function unb64u(str) {
    const s = String(str || "").replace(/=+$/, "").replace(/-/g, "+").replace(/_/g, "/");
    const bin = atob(s + "=".repeat((4 - (s.length % 4)) % 4));
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }
  const kind = (phone) => (phone === true ? "phone" : "desktop");
  function createOptions(ch) {   // navigator.credentials.create({publicKey}) from the server's register challenge
    return { challenge: unb64u(ch.challenge), rp: ch.rp, user: { id: unb64u(ch.user.id), name: ch.user.name, displayName: ch.user.displayName },
      pubKeyCredParams: ALGS.map((alg) => ({ type: "public-key", alg })),
      authenticatorSelection: { residentKey: "required", requireResidentKey: true, userVerification: "required" },
      attestation: "none", timeout: ch.timeout || 120000 };
  }
  function getOptions(ch) {   // navigator.credentials.get({publicKey}) from the login challenge: discoverable, no credential list
    return { challenge: unb64u(ch.challenge), rpId: ch.rpId, userVerification: "required", timeout: ch.timeout || 120000, allowCredentials: [] };
  }
  function registration(cred) {   // POST /auth/register's body: the SPKI key and the authenticator data, no attestation object
    const r = cred.response;
    const spki = typeof r.getPublicKey === "function" ? r.getPublicKey() : null;
    if (!spki) throw new Error("this browser does not hand over the passkey's public key (getPublicKey) — update it");
    return { id: b64u(cred.rawId), spki: b64(spki), alg: r.getPublicKeyAlgorithm(), authData: b64u(r.getAuthenticatorData()), clientDataJSON: b64u(r.clientDataJSON) };
  }
  function assertion(cred) {   // POST /auth/login's body
    const r = cred.response;
    return { id: b64u(cred.rawId), authData: b64u(r.authenticatorData), clientDataJSON: b64u(r.clientDataJSON), signature: b64u(r.signature) };
  }
  // Q-1302-8: hidden on a phone → "lock" (the session answers nothing until the fingerprint); visible again after having been
  // hidden → "verify" (the passkey prompt); a desktop → null; the first visible of a page → null
  function onVisibility(kind, hidden, wasHidden) {
    if (kind !== "phone") return null;
    if (hidden) return "lock";
    return wasHidden ? "verify" : null;
  }
  const needsVerify = (status) => status === 401;
  // INF-259 M3(c), Q-M3C: a high-impact verb on :8441 after 15 min answers 401 {reverify: true} — the session is fine, the
  // passkey is asked once and the request goes again; any other 401 (no session) is the lock screen
  async function isReverify(r) {
    if (!r || r.status !== 401) return false;
    try { return (await r.clone().json())?.reverify === true; } catch { return false; }
  }
  function enrolToken(hash) { const m = /(?:^#|[#&?])t=([A-Za-z0-9_-]{16,})(?:&|$)/.exec(hash || ""); return m ? m[1] : null; }
  const mode = (pathname) => (/^\/enrol\/?$/.test(pathname || "") ? "enrol" : "login");
  return { ALGS, b64, b64u, unb64u, kind, createOptions, getOptions, registration, assertion, onVisibility, needsVerify, isReverify, enrolToken, mode };
})();
if (typeof module !== "undefined") module.exports = Pubauth;

// ---- the AFOS page's runtime (the page with the header bar; the login page runs login.js instead) ----
if (typeof document !== "undefined" && document.getElementById("bar")) (() => {
  let ME = null, wasHidden = false, verifying = null;
  const rawFetch = window.fetch.bind(window);
  const kindNow = () => Pubauth.kind(typeof Phone !== "undefined" && Phone.detect({ width: innerWidth, height: innerHeight,
    coarse: matchMedia("(pointer: coarse)").matches, search: location.search }));
  const post = (path, body) => rawFetch(path, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body || {}) });
  function lockScreen(text, button) {   // over everything: nothing of the page is readable while the session is locked
    let box = document.getElementById("pubauth-lock");
    if (!box) {
      box = document.createElement("div");
      box.id = "pubauth-lock";
      box.setAttribute("role", "dialog");
      box.style.cssText = "position:fixed;inset:0;z-index:100000;background:#0e1116;color:#e8ecf2;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:14px;font:16px system-ui,sans-serif;text-align:center;padding:24px";
      box.innerHTML = '<div style="font-size:1.5em;letter-spacing:.12em">AFOS</div><div id="pubauth-text"></div><button id="pubauth-go" type="button" style="padding:12px 24px;border-radius:999px;border:1px solid #2a3342;background:#1c2330;color:inherit;font:inherit">Unlock</button>';
      box.querySelector("#pubauth-go").addEventListener("click", () => verify());
      document.body.appendChild(box);
    }
    box.querySelector("#pubauth-text").textContent = text;
    box.querySelector("#pubauth-go").hidden = !button;
  }
  const unlockScreen = () => document.getElementById("pubauth-lock")?.remove();
  function verify() {   // the passkey again: a fresh session replaces the locked or expired one
    if (verifying) return verifying;
    verifying = (async () => {
      try {
        const r0 = await post("/auth/challenge", { flow: "login" });
        const ch = await r0.json();
        if (!r0.ok) throw new Error(ch.error || "no challenge");
        const cred = await navigator.credentials.get({ publicKey: Pubauth.getOptions(ch) });
        const r = await post("/auth/login", { ...Pubauth.assertion(cred), kind: kindNow() });
        if (!r.ok) throw new Error((await r.json()).error || "refused");
        wasHidden = false;
        unlockScreen();
        return true;
      } catch (e) {
        lockScreen(`Locked — ${e && e.message ? e.message : e}`, true);
        return false;
      } finally { verifying = null; }
    })();
    return verifying;
  }
  document.addEventListener("visibilitychange", () => {
    const act = Pubauth.onVisibility(ME?.kind, document.hidden, wasHidden);
    if (document.hidden && ME) wasHidden = true;
    if (act === "lock") { navigator.sendBeacon("/auth/lock", "{}"); lockScreen("Locked", false); }
    if (act === "verify") { lockScreen("Unlock AFOS with your passkey", true); verify(); }
  });
  window.fetch = async (...args) => {   // a 401 from any read or send: the session is gone (locked, idle, 30 days) — the lock screen
    const r = await rawFetch(...args);
    if (!ME || !Pubauth.needsVerify(r.status) || String(args[0]).startsWith("/auth/")) return r;
    if (await Pubauth.isReverify(r)) return (await verify()) ? rawFetch(...args) : r;   // Q-M3C: one touch, then the same request once more
    lockScreen("Unlock AFOS with your passkey", true); verify();
    return r;
  };
  rawFetch("/auth/me").then((r) => (r.ok ? r.json() : r.status === 401 ? { gone: true } : null)).then((me) => {
    if (me?.gone) location.replace("/login");
    else if (me?.public) ME = me;
  }).catch(() => {});
})();
