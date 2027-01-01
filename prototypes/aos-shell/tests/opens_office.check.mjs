// CFG-1474 follow-up in a real headless Chrome (tests/test_opens_chrome.py), on tests/test_qpin_chrome.py's offline test server
// with a fake Collabora Online (tests/fake_editor.py; CFG-1507 C3: the embedded office, never the desktop LibreOffice). The user
// 2026-12-12, verbatim: "these should always be opened within AFOS tabs whenever possible, not as separate browser windows on top";
// Q-1474-TAB: "The opening session's tab" (no presentation widget on this desk, CFG-1741). A chat widget is made beside the chat
// and shows alpha; an office document alpha opens through POST /api/opens (what open-file.sh sends) lands in THAT widget — its
// button in the widget's tab row, the widget's tab, the editor's frame laid over the widget's slot — and one a session open nowhere
// opens lands in the primary chat widget as a background tab (CFG-1753); so does one whose widget closed before the page took it —
// shown, with its button there (Q-1474-TAB's fallback is the primary chat widget). Prints one JSON line.
// Usage: node tests/opens_office.check.mjs <afos-base> <alpha's document> <the other session's document> <alpha's third document>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, alphaDoc, otherDoc, raceDoc] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-opens-office-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors }, posts = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
page.on("request", (q) => { const p = new URL(q.url()).pathname; if (q.method() === "POST" && ["/api/office", "/api/office-doc", "/api/open"].includes(p)) posts.push([p, q.postDataJSON()]); });
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const state = async () => (await fetch(base + "/api/state")).json();
const wait = (ms) => page.waitForTimeout(ms);
const until = async (f, ms = 10000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await wait(150); } };
const step = async (name, f) => { try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 400)}`); } };
const W = ".area.chatw[data-w='chatw-1']";
const rect = (r) => (r ? { left: Math.round(r.left), top: Math.round(r.top), width: Math.round(r.width), height: Math.round(r.height) } : null);
const look = () => page.evaluate((W) => {
  const docs = (sel) => [...document.querySelectorAll(sel)].map((b) => b.dataset.doc + (b.classList.contains("on") ? "*" : ""));
  const r = (n) => { const b = n && n.getBoundingClientRect(); return b ? { left: Math.round(b.left), top: Math.round(b.top), width: Math.round(b.width), height: Math.round(b.height) } : null; };
  const f = document.querySelector("#odocs iframe.odoc-frame:not([hidden])");
  return { widget: { docs: docs(`${W} .chatw-tabs .odoc-tab`), active: chatwRec("chatw-1").active, tabs: chatwRec("chatw-1").tabs, slot: r(document.querySelector(`${W} .odoc-slot`)) },
    main: { docs: docs(".area.chat .tabs .odoc-tab"), active: activeTab },
    frame: f ? { name: f.name, sandbox: f.getAttribute("sandbox"), rect: r(f), origin: new URL(f.getAttribute("src") || f.src || "http://x", location.href).origin } : null,
    frames: document.querySelectorAll("#odocs iframe.odoc-frame").length };
}, W);
// words: his order (open-file.sh --ordered) — CFG-1753 (Q-1753-BG): only then is the document shown; without, its button arrives only
const ask = (path, project, words = "") => post("/api/opens", { op: "request", path, project, words });

await post("/api/mosaic", { mode: "columns" });
await post("/api/layout", { cols: ["left", "center", "c1", "right"] });   // a fourth column: the read gives it an empty widget
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await wait(900);

await step("a chat widget beside the chat, showing alpha", async () => {
  const eid = await page.evaluate(() => S.layout.empty[0] || null);
  await page.click(`#desk .area.empty[data-w='${eid}'] .wpick-list > button:first-child`);   // "Chat"
  await page.waitForSelector(W, { timeout: 10000 });
  await page.click(`${W} .tab-add`);
  await page.waitForSelector("#tabmenu input[data-kind='session']", { timeout: 5000 });
  await page.fill("#tabmenu input[data-kind='session']", "alpha");
  await page.press("#tabmenu input[data-kind='session']", "Enter");
  out.before = await until(async () => { const l = await look(); return l.widget.active === "alpha" ? l : null; }) || await look();
  await wait(500);   // its tabs reach the server (POST /api/chatw), which picks the place from them
});
await step("alpha opens a document he asked for: it lands in alpha's chat widget, the editor's frame over the widget's slot", async () => {
  out.answer = await ask(alphaDoc, "alpha", "open the offer for me");
  await page.evaluate(() => loadFS());   // the fleet-state poll, now rather than in up to 5 s
  out.landed = await until(async () => { const l = await look(); return l.widget.docs.length ? l : null; }) || await look();
  out.loaded = await until(async () => { const l = await look(); return l.frame && l.frame.rect && l.frame.rect.width > 100 ? l : null; }) || await look();
  // the stub editor inside the frame: it got Host_PostmessageReady and said Document_Loaded
  const fr = page.frames().find((f) => f.name() === `odoc-${out.answer.key}`);
  out.handshake = fr ? await until(async () => { const g = await fr.evaluate(() => ({ got: window.__got.map((x) => x.msg.MessageId), posted: window.__posted.map((m) => m.Values.Status || m.MessageId), tlen: document.body.dataset.tokenLen })).catch(() => null); return g && g.got.includes("Host_PostmessageReady") ? g : null; }) : null;
  out.stored = (await state()).chatw;
  out.pageOrigin = await page.evaluate(() => location.origin);
  out.officeOrigin = await page.evaluate(() => S.office.origin);
});
await step("a session open nowhere opens one on its own: the primary chat widget, its button only (CFG-1753)", async () => {
  out.active2_before = await page.evaluate(() => activeTab);
  out.answer2 = await ask(otherDoc, "gamma");
  await page.evaluate(() => loadFS());
  out.landed2 = await until(async () => { const l = await look(); return l.main.docs.length ? l : null; }) || await look();
});
await step("the widget chosen for it closes before the page takes it: the primary chat widget, its button there", async () => {
  let release, held = false;
  const gate = new Promise((r) => { release = r; });
  await page.route("**/api/opens", async (route) => {   // the page's take waits until the widget is gone
    if (route.request().method() === "POST" && route.request().postDataJSON()?.op === "take") { held = true; await gate; }
    await route.continue();
  });
  out.answer3 = await ask(raceDoc, "alpha", "show me the sketch");   // alpha is still shown in chatw-1: the server picks it
  await page.evaluate(() => loadFS());
  await until(async () => held, 8000);
  await page.evaluate(() => closeWidget("chatw-1"));
  out.closed = await page.evaluate(() => chatwIds());
  release();
  const key = out.answer3.key;
  out.landed3 = await until(async () => { const l = await look(); return l.main.docs.some((d) => d.startsWith(key)) ? l : null; }) || await look();
  await wait(800);
  out.after3 = await look();
  out.docs3 = (await (await fetch(base + "/api/office-doc")).json()).docs;
  out.posts = posts;
});
console.log(JSON.stringify(out));
await ctx.close();
