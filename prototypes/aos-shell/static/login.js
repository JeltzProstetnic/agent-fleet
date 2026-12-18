"use strict";
// The login and enrol page (CFG-1302 S4): the DOM half of login.html, over Pubauth (pubauth.js) and Phone (phone.js).
// /login: one button, the passkey prompt, then POST /auth/login and the page goes to "/". /enrol#t=<token>: the one-time
// link's token goes with the register challenge and the registration; the device's passkey is created with user
// verification required. The device kind (phone or desktop, Q-1302-8) is phone.js's verdict on this viewport.
(() => {
  const $ = (id) => document.getElementById(id);
  const mode = Pubauth.mode(location.pathname), token = Pubauth.enrolToken(location.hash);
  const go = $("login-go"), note = $("login-note"), why = $("login-why");
  const kind = () => Pubauth.kind(Phone.detect({ width: innerWidth, height: innerHeight, coarse: matchMedia("(pointer: coarse)").matches, search: location.search }));
  const post = (path, body) => fetch(path, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body || {}) });
  const say = (text, warn) => { note.textContent = text; note.classList.toggle("warn", !!warn); };
  if (mode === "enrol") {
    go.textContent = "Add this device";
    why.textContent = token ? "Enrol this device's passkey for AFOS. The link works once, for ten minutes." : "This enrol link carries no token — ask for a new one.";
    if (!token) go.disabled = true;
  } else {
    why.textContent = "Sign in with your passkey.";
  }
  if (!window.PublicKeyCredential || !navigator.credentials) { say("This browser has no passkeys.", true); go.disabled = true; }
  async function run() {
    go.disabled = true;
    say(mode === "enrol" ? "Creating the passkey…" : "Asking for your passkey…");
    try {
      const r0 = await post("/auth/challenge", mode === "enrol" ? { flow: "register", token } : { flow: "login" });
      const ch = await r0.json();
      if (!r0.ok) throw new Error(ch.error || "refused");
      let body;
      if (mode === "enrol") {
        const cred = await navigator.credentials.create({ publicKey: Pubauth.createOptions(ch) });
        body = { ...Pubauth.registration(cred), token, kind: kind(), label: (navigator.userAgentData && navigator.userAgentData.platform) || navigator.platform || "" };
      } else {
        const cred = await navigator.credentials.get({ publicKey: Pubauth.getOptions(ch) });
        body = { ...Pubauth.assertion(cred), kind: kind() };
      }
      const r = await post(mode === "enrol" ? "/auth/register" : "/auth/login", body);
      const a = await r.json();
      if (!r.ok) throw new Error(a.error || "refused");
      say(mode === "enrol" ? "Device added. Opening AFOS…" : "Signed in. Opening AFOS…");
      location.replace("/");
    } catch (e) {
      say(String((e && e.message) || e), true);
      go.disabled = false;
    }
  }
  go.addEventListener("click", run);
})();
