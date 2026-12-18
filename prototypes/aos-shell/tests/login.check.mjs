// CFG-1302 S4: the login and enrol page in a real headless Chrome at a phone's size (412×915, touch), with Chromium's
// VIRTUAL AUTHENTICATOR (CDP WebAuthn domain: ctap2, internal, resident keys, user verification) — so navigator.credentials
// .create() and .get() run for real and the bodies login.js posts are what a real browser produces. The server is the plain
// test listener (http://localhost:<port> is a secure context; RP ID "localhost"); its /auth routes do not exist there, so the
// three are answered by this script: the challenge is canned, the posted bodies are recorded and printed for the Python side
// to run through aos/webauthn.py's verifier. Measured too: the button is thumb-sized and inside the screen, nothing overflows.
// Prints one JSON line. Usage: node tests/login.check.mjs <afos-base> <enrol-token>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, token = "testtoken0123456789abcdef"] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const C1 = "cmVnaXN0ZXItY2hhbGxlbmdlLTAxMjM0NTY3ODkwMTIzNDU2Nzg5", C2 = "bG9naW4tY2hhbGxlbmdlLTAxMjM0NTY3ODkwMTIzNDU2Nzg5MDE";
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-login-")), {
  executablePath: exe, headless: true, chromiumSandbox: true,
  viewport: { width: 412, height: 915 }, isMobile: true, hasTouch: true, deviceScaleFactor: 2 });
const page = await ctx.newPage();
const errors = [], posted = { register: null, login: null, challenges: [] };
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 400)));
const cdp = await ctx.newCDPSession(page);
await cdp.send("WebAuthn.enable");
await cdp.send("WebAuthn.addVirtualAuthenticator", { options: { protocol: "ctap2", transport: "internal", hasResidentKey: true,
  hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true } });
// the plain listener serves login.html only as a static file; the public listener's /login and /enrol routes are answered here
// with its bytes, so the page sees the real paths (login.js reads its mode from the pathname)
const html = await (await fetch(`${base.replace("localhost", "127.0.0.1")}/login.html`)).text();
await page.route(/\/(login|enrol)$/, async (r) => r.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: html }));
await page.route("**/auth/challenge", async (r) => {
  const body = r.request().postDataJSON();
  posted.challenges.push(body);
  const answer = body.flow === "register"
    ? { challenge: C1, rp: { id: "localhost", name: "AFOS" }, user: { id: "dXNlci1oYW5kbGU", name: "afos", displayName: "AFOS" }, timeout: 120000 }
    : { challenge: C2, rpId: "localhost", timeout: 120000 };
  await r.fulfill({ status: 200, json: answer });
});
await page.route("**/auth/register", async (r) => { posted.register = r.request().postDataJSON(); await r.fulfill({ status: 200, json: { ok: true, kind: posted.register.kind } }); });
await page.route("**/auth/login", async (r) => { posted.login = r.request().postDataJSON(); await r.fulfill({ status: 200, json: { ok: true, kind: posted.login.kind } }); });

const box = (sel) => page.evaluate((s) => {
  const e = document.querySelector(s);
  if (!e) return null;
  const r = e.getBoundingClientRect(), cs = getComputedStyle(e);
  return { text: e.textContent.trim(), disabled: !!e.disabled, shown: cs.display !== "none" && r.width > 0 && r.height > 0,
    l: Math.round(r.left), t: Math.round(r.top), r: Math.round(r.right), b: Math.round(r.bottom), w: Math.round(r.width), h: Math.round(r.height) };
}, sel);
const layout = async () => ({
  vw: await page.evaluate(() => innerWidth), vh: await page.evaluate(() => innerHeight),
  docOverflowX: await page.evaluate(() => document.documentElement.scrollWidth - innerWidth),
  go: await box("#login-go"), why: await box("#login-why"), note: await box("#login-note"),
  title: await page.title(),
});

// ---- enrol: the link with its token, "Add this device", the passkey created, the registration posted, then "/" ----
await page.goto(`${base}/enrol#t=${token}`, { waitUntil: "domcontentloaded" });
await page.waitForSelector("#login-go", { timeout: 30000 });
await page.waitForTimeout(200);
const enrol = await layout();
await page.click("#login-go");
await page.waitForURL((u) => new URL(u).pathname === "/", { timeout: 30000 }).catch((e) => errors.push("enrol did not reach /: " + e.message));
const afterEnrol = new URL(page.url()).pathname;

// ---- login: the passkey asked, the assertion posted, then "/" ----
await page.goto(`${base}/login`, { waitUntil: "domcontentloaded" });
await page.waitForSelector("#login-go", { timeout: 30000 });
await page.waitForTimeout(200);
const login = await layout();
await page.click("#login-go");
await page.waitForURL((u) => new URL(u).pathname === "/", { timeout: 30000 }).catch((e) => errors.push("login did not reach /: " + e.message));
const afterLogin = new URL(page.url()).pathname;

// ---- the enrol page without a token says so ----
await page.goto(`${base}/enrol`, { waitUntil: "domcontentloaded" });
await page.waitForSelector("#login-go", { timeout: 30000 });
const noToken = await layout();

await ctx.close();
console.log(JSON.stringify({ errors, enrol, afterEnrol, login, afterLogin, noToken, posted, origin: new URL(base).origin, C1, C2 }));
