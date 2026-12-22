// static/pubauth.js (CFG-1302 S4, Q-1302-8): the pure half of the page's passkey part — base64url, the WebAuthn options
// from the server's challenge, the request bodies from a PublicKeyCredential, the device kind, the visibility rule (a phone
// locks behind another app and verifies when it comes back; a desktop does nothing here), the enrol link's token.
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { test } from "node:test";

const require = createRequire(import.meta.url);
const Pubauth = require("../static/pubauth.js");

const bytes = (...xs) => new Uint8Array(xs);

test("base64url round-trips bytes and strips the padding", () => {
  const b = bytes(0, 1, 2, 250, 251, 252, 253, 254, 255);
  const s = Pubauth.b64u(b);
  assert.equal(s, "AAEC-vv8_f7_", "URL-safe alphabet, no =");
  assert.deepEqual(Array.from(Pubauth.unb64u(s)), Array.from(b));
  assert.deepEqual(Array.from(Pubauth.unb64u("AAEC-vv8_f7_==")), Array.from(b), "padding is tolerated");
  assert.equal(Pubauth.b64u(b.buffer), s, "an ArrayBuffer works too");
  assert.equal(Pubauth.b64(bytes(255, 254)), "//4=", "plain base64 for the SPKI");
  assert.equal(Pubauth.unb64u("").length, 0);
});

test("the device kind: a phone by phone.js's verdict, else a desktop — the stricter rule", () => {
  assert.equal(Pubauth.kind(true), "phone");
  assert.equal(Pubauth.kind(false), "desktop");
  assert.equal(Pubauth.kind(undefined), "desktop");
  assert.equal(Pubauth.kind("phone"), "desktop", "only the boolean verdict counts");
});

test("the create options come from the register challenge: discoverable, user verification required, no attestation", () => {
  const ch = { challenge: "AAEC", rp: { id: "afos.example.org", name: "AFOS" }, user: { id: "_w", name: "afos", displayName: "AFOS" }, timeout: 120000 };
  const o = Pubauth.createOptions(ch);
  assert.deepEqual(Array.from(o.challenge), [0, 1, 2]);
  assert.deepEqual(o.rp, ch.rp);
  assert.deepEqual(Array.from(o.user.id), [255]);
  assert.deepEqual(o.pubKeyCredParams.map((p) => p.alg), [-7, -8, -257]);
  assert.ok(o.pubKeyCredParams.every((p) => p.type === "public-key"));
  assert.deepEqual(o.authenticatorSelection, { residentKey: "required", requireResidentKey: true, userVerification: "required" });
  assert.equal(o.attestation, "none");
  assert.equal(o.timeout, 120000);
  assert.equal(Pubauth.createOptions({ ...ch, timeout: undefined }).timeout, 120000);
});

test("the get options come from the login challenge: discoverable (no credential list), verification required", () => {
  const o = Pubauth.getOptions({ challenge: "AQID", rpId: "afos.example.org", timeout: 60000 });
  assert.deepEqual(Array.from(o.challenge), [1, 2, 3]);
  assert.equal(o.rpId, "afos.example.org");
  assert.equal(o.userVerification, "required");
  assert.deepEqual(o.allowCredentials, []);
  assert.equal(o.timeout, 60000);
});

test("a registration body carries the SPKI key, the algorithm and the authenticator data — no attestation object", () => {
  const cred = { rawId: bytes(9, 9), response: {
    getPublicKey: () => bytes(48, 1).buffer, getPublicKeyAlgorithm: () => -7, getAuthenticatorData: () => bytes(7, 7, 7), clientDataJSON: bytes(123, 125).buffer,
    attestationObject: bytes(1) } };
  assert.deepEqual(Pubauth.registration(cred), { id: "CQk", spki: "MAE=", alg: -7, authData: "BwcH", clientDataJSON: "e30" });
  const old = { rawId: bytes(1), response: { getPublicKeyAlgorithm: () => -7, getAuthenticatorData: () => bytes(1), clientDataJSON: bytes(1) } };
  assert.throws(() => Pubauth.registration(old), /getPublicKey/, "a browser without getPublicKey is told so");
  const nul = { rawId: bytes(1), response: { getPublicKey: () => null, getPublicKeyAlgorithm: () => -7, getAuthenticatorData: () => bytes(1), clientDataJSON: bytes(1) } };
  assert.throws(() => Pubauth.registration(nul), /getPublicKey/);
});

test("an assertion body carries the authenticator data, the client data and the signature", () => {
  const cred = { rawId: bytes(9), response: { authenticatorData: bytes(1, 2), clientDataJSON: bytes(3), signature: bytes(4, 5, 6).buffer, userHandle: bytes(0) } };
  assert.deepEqual(Pubauth.assertion(cred), { id: "CQ", authData: "AQI", clientDataJSON: "Aw", signature: "BAUG" });
});

test("Q-1302-8: a phone locks when hidden and verifies when it comes back; a desktop does nothing here", () => {
  assert.equal(Pubauth.onVisibility("phone", true, false), "lock");
  assert.equal(Pubauth.onVisibility("phone", true, true), "lock");
  assert.equal(Pubauth.onVisibility("phone", false, true), "verify");
  assert.equal(Pubauth.onVisibility("phone", false, false), null, "the first visible of a fresh page is not a return");
  for (const h of [true, false]) for (const w of [true, false]) {
    assert.equal(Pubauth.onVisibility("desktop", h, w), null);
    assert.equal(Pubauth.onVisibility(undefined, h, w), null, "no session known yet: nothing");
  }
  assert.equal(Pubauth.needsVerify(401), true);
  assert.equal(Pubauth.needsVerify(403), false);
  assert.equal(Pubauth.needsVerify(200), false);
});

test("INF-259 M3(c), Q-M3C: a 401 with reverify is one passkey touch and the request once more; any other 401 is not", async () => {
  const res = (status, body) => ({ status, clone() { return { json: async () => { if (body === undefined) throw new Error("no json"); return body; } }; } });
  assert.equal(await Pubauth.isReverify(res(401, { error: "x", reverify: true })), true);
  assert.equal(await Pubauth.isReverify(res(401, { error: "sign in" })), false, "the session is gone: the lock screen, as before");
  assert.equal(await Pubauth.isReverify(res(401, { reverify: "yes" })), false);
  assert.equal(await Pubauth.isReverify(res(401)), false, "not JSON");
  assert.equal(await Pubauth.isReverify(res(403, { reverify: true })), false);
  assert.equal(await Pubauth.isReverify(res(200, { reverify: true })), false);
  assert.equal(await Pubauth.isReverify(null), false);
});

test("the enrol link's token and the page's mode", () => {
  assert.equal(Pubauth.enrolToken("#t=abcdefghijklmnop_-0123456789"), "abcdefghijklmnop_-0123456789");
  assert.equal(Pubauth.enrolToken("#x=1&t=abcdefghijklmnopq"), "abcdefghijklmnopq");
  assert.equal(Pubauth.enrolToken("#t=short"), null, "a real token is longer");
  assert.equal(Pubauth.enrolToken("#t=abcdefghijklmnop!"), null, "only the urlsafe alphabet");
  assert.equal(Pubauth.enrolToken(""), null);
  assert.equal(Pubauth.enrolToken(undefined), null);
  assert.equal(Pubauth.mode("/enrol"), "enrol");
  assert.equal(Pubauth.mode("/enrol/"), "enrol");
  assert.equal(Pubauth.mode("/login"), "login");
  assert.equal(Pubauth.mode("/"), "login");
  assert.equal(Pubauth.mode("/enrolx"), "login");
});
