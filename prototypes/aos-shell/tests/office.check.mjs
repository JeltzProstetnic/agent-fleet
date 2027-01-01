// The embedded office (CFG-1507 C3, Q-1507-RETIRE "Yes to both") in a real Chromium, offline: the pytest side runs AFOS with a fake
// Collabora Online (tests/fake_editor.py) and two recent documents. A click on an office document in the Documents widget asks AFOS
// for the embedded office (POST /api/office-doc open) — never the desktop dock (/api/office) nor the PC's app (/api/open) — and gives
// it a button in the chat's tab row (document icon + 3 letters, the full name in the tooltip); its tab shows the slot, and the
// editor's iframe — loaded from the OFFICE LISTENER's origin, sandboxed, by the SDK's form post — is laid over it; the frame's
// scripts cannot read the page nor call /api as it; the handshake (Frame_Ready → Host_PostmessageReady → Document_Loaded) ends the
// loading note; the chat line below names the document; another tab hides the frame, the button brings it back; × posts Action_Save
// and Action_Close, then closes the record: the button goes and the chat goes back to the Coordinator. A pdf opens as before.
// Phase "off" (AOS_OFFICE_PHASE=off, the office unconfigured): the click shows the one-line notice in the presentation widget and
// asks nothing of the dock or the PC. Env: AOS_OFFICE_BASE, AOS_OFFICE_PHASE. Prints one JSON line; exit 0.
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const base = process.env.AOS_OFFICE_BASE, phase = process.env.AOS_OFFICE_PHASE || "on";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const errors = [], out = { phase }, posts = [];
const step = async (name, f) => { try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 400)}`); } };
const until = async (f, ms = 8000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await sleep(100); } };

const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-office-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
page.on("pageerror", (e) => errors.push("page: " + String(e.message || e).slice(0, 200)));
// the page's own POSTs (the editor's frame makes its probe POST too — recorded apart, with whether the browser let it through)
const frameReqs = [];
page.on("request", (q) => { const p = new URL(q.url()).pathname; if (q.frame() !== page.mainFrame()) { frameReqs.push({ p, method: q.method(), state: "sent" }); return; }
  if (q.method() === "POST" && ["/api/office", "/api/office-doc", "/api/open", "/api/chat"].includes(p)) posts.push([p, JSON.parse(q.postData() || "{}"), Date.now()]); });
page.on("requestfailed", (q) => { if (q.frame() !== page.mainFrame()) { const r = frameReqs.find((x) => x.p === new URL(q.url()).pathname && x.method === q.method() && x.state === "sent"); if (r) r.state = "failed: " + (q.failure()?.errorText || "?"); } });
page.on("requestfinished", (q) => { if (q.frame() !== page.mainFrame()) { const r = frameReqs.find((x) => x.p === new URL(q.url()).pathname && x.method === q.method() && x.state === "sent"); if (r) r.state = "finished"; } });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.topics .tile[data-id='doc:1']", { timeout: 30000 });
const odoc = (op) => posts.filter(([p, b]) => p === "/api/office-doc" && b.op === op).map(([, b, t]) => ({ ...b, t }));
const rect = (sel) => page.evaluate((sel) => { const n = document.querySelector(sel), b = n && n.getBoundingClientRect(); return b ? { left: Math.round(b.left), top: Math.round(b.top), width: Math.round(b.width), height: Math.round(b.height) } : null; }, sel);
const frameOf = (key) => page.frames().find((f) => f.name() === `odoc-${key}`) || null;

if (phase === "off") {
  await step("the office not running: the click shows the one-line notice in the presentation widget — nothing else is asked", async () => {
    await page.click(".area.topics .tile[data-id='doc:1']");
    out.opened = await until(async () => odoc("open")[0] || null);
    out.note = await until(async () => page.$eval(".area.chat > .body .onote", (n) => n.textContent).catch(() => null));
    await sleep(600);
    out.active = await page.evaluate(() => activeTab);
    out.buttons = await page.$$eval(".area.chat .tabs .doc-tab", (xs) => xs.length);
    out.posts = posts.map(([p, b]) => [p, b.op || b.id || ""]);
  });
  console.log(JSON.stringify({ ...out, errors }));
  await ctx.close();
  process.exit(0);
}
// Phase "expiry" (C3 review finding 2): App_TokenExpiring → the page renews the token (op renew) and hands it to the running editor
// by Reset_Access_Token (to the office origin, never "*"); App_TokenExpired → the frame stays shown (the editor's own save-failed /
// Download as stays reachable), a notice says so; the first × closes nothing and says what a second one does; the second closes it
if (phase === "expiry") {
  await step("expiry: renew at App_TokenExpiring, the frame kept at App_TokenExpired, × twice to close", async () => {
    await page.click(".area.topics .tile[data-id='doc:1']");
    const key = await until(async () => page.$eval(".area.chat .tabs .odoc-tab", (b) => b.dataset.doc).catch(() => null));
    out.key = key;
    let fr = null;
    await until(async () => { fr = frameOf(key); return fr && await fr.evaluate(() => window.__got.some((x) => x.msg.MessageId === "Host_PostmessageReady")).catch(() => false); }, 10000);
    await fr.evaluate(() => window.__post("App_TokenExpiring", { Timeout: 900 }));
    out.renew = await until(async () => odoc("renew").at(-1) || null);
    out.reset = await until(async () => fr.evaluate(() => { const g = window.__got.find((x) => x.msg.MessageId === "Reset_Access_Token");
      return g ? { origin: g.origin, tlen: String(g.msg.Values.token || "").length, ttl: String(g.msg.Values.token_ttl || "") } : null; }).catch(() => null));
    await fr.evaluate(() => window.__post("App_TokenExpired", {}));
    out.expiredNote = await until(async () => page.$eval(".area.chat > .body .onote", (n) => n.textContent).catch(() => null));
    out.frameShown = await page.$eval(`#odocs iframe[name='odoc-${key}']`, (f) => !f.hidden).catch(() => null);
    await page.click(".area.chat .tabs .odoc-tab .x");
    await sleep(1200);
    out.afterFirstX = { closes: odoc("close").length, button: !!(await page.$(".area.chat .tabs .odoc-tab")), frame: !!(await page.$(`#odocs iframe[name='odoc-${key}']`)),
      note: await page.$eval(".area.chat > .body .onote", (n) => n.textContent).catch(() => null),
      editorGot: await fr.evaluate(() => window.__got.map((x) => x.msg.MessageId)).catch(() => null) };
    await page.click(".area.chat .tabs .odoc-tab .x");
    out.close = await until(async () => odoc("close").at(-1) || null);
    out.gone = await until(async () => ((await page.$(".area.chat .tabs .odoc-tab")) ? null : "gone"), 8000) || "still there";
  });
  console.log(JSON.stringify({ ...out, errors }));
  await ctx.close();
  process.exit(0);
}

await step("a click on an office document: the embedded office, a button, its slot, the frame over it", async () => {
  await page.click(".area.topics .tile[data-id='doc:1']");
  out.opened = await until(async () => odoc("open")[0] || null);
  out.active = await until(async () => { const a = await page.evaluate(() => activeTab); return a.startsWith("office:") ? a : null; });
  out.button = await until(async () => page.$eval(".area.chat .tabs .odoc-tab", (b) => ({ key: b.dataset.doc, label: b.querySelector(".tname").textContent,
    title: b.title, icon: !!b.querySelector("svg"), on: b.classList.contains("on") })).catch(() => null));
  const key = out.button && out.button.key;
  out.frame = await until(async () => page.$eval(`#odocs iframe[name='odoc-${key}']:not([hidden])`, (f) => ({ sandbox: f.getAttribute("sandbox"), allow: f.getAttribute("allow"),
    rect: (({ left, top, width, height }) => ({ left: Math.round(left), top: Math.round(top), width: Math.round(width), height: Math.round(height) }))(f.getBoundingClientRect()) })).catch(() => null), 10000);
  out.slot = await rect(".area.chat .odoc-slot");
  out.bar_top = (await rect(".area.chat .chatbar"))?.top;
  const fr = frameOf(key);
  out.inside = fr ? await until(async () => fr.evaluate(async (pageOrigin) => {   // what the editor's scripts can and cannot do from their own origin
    if (!window.__got.some((x) => x.msg.MessageId === "Host_PostmessageReady")) return null;
    let parentDom, apiPost, apiGet;
    try { parentDom = window.parent.document.title ? "read" : "read"; } catch { parentDom = "blocked"; }
    try { const r = await fetch(pageOrigin + "/api/office-doc", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ op: "close", id: "x" }) }); apiPost = "status " + r.status; } catch { apiPost = "blocked"; }
    try { const r = await fetch(pageOrigin + "/api/state"); await r.json(); apiGet = "read"; } catch { apiGet = "blocked"; }
    return { origin: location.origin, parentDom, apiPost, apiGet, tlen: Number(document.body.dataset.tokenLen), ttl: document.body.dataset.ttl,
      got: window.__got.map((x) => [x.origin, x.msg.MessageId]), posted: window.__posted.map((m) => m.Values.Status || m.MessageId), storage: (() => { try { localStorage.setItem("x", "1"); return "ok"; } catch { return "blocked"; } })() };
  }, new URL(base).origin).catch(() => null), 10000) : null;
  out.note = await page.$eval(".area.chat .odoc-slot .odoc-note", (n) => ({ text: n.textContent, hidden: n.hidden })).catch(() => null);
  out.pageOrigin = new URL(base).origin;
  out.officeOrigin = await page.evaluate(() => S.office.origin);
});
await step("the line below a document names it, and leaves the box once it is in the queue", async () => {
  await page.fill(".area.chat .chat.odoc #chat-in", "summarize this");
  await page.press(".area.chat .chat.odoc #chat-in", "Enter");
  out.chat = await until(async () => posts.filter(([p]) => p === "/api/chat").map(([, b]) => b).at(-1) || null);
  out.cleared = await until(async () => page.$eval(".area.chat .chat.odoc #chat-in", (i) => (i.value === "" ? "cleared" : null)).catch(() => null), 5000) || "still there";
});
await step("another tab hides the frame; its button brings it back", async () => {
  const key = out.button.key;
  await page.evaluate(() => openTab(S.coordinator));
  out.hidden = await until(async () => page.$eval(`#odocs iframe[name='odoc-${key}']`, (f) => f.hidden).catch(() => null));
  out.frames_kept = await page.$$eval("#odocs iframe.odoc-frame", (xs) => xs.length);
  await page.click(".area.chat .tabs .odoc-tab");
  out.shown_again = await until(async () => page.$eval(`#odocs iframe[name='odoc-${key}']`, (f) => !f.hidden).catch(() => null));
  const fr = frameOf(key);
  out.reloaded = fr ? await fr.evaluate(() => window.__posted.filter((m) => m.Values.Status === "Frame_Ready").length) : null;   // 1: the same frame, never reloaded
});
await step("× tells the editor to save and close, then the record goes: the button and the frame too, the chat back to the Coordinator", async () => {
  const key = out.button.key, fr = frameOf(key);
  await page.click(".area.chat .tabs .odoc-tab .x");
  // the editor hears Action_Save and Action_Close first (read while its frame is still there), the record is closed after
  out.editor_got = fr ? await until(async () => { const g = await fr.evaluate(() => window.__got.map((x) => x.msg.MessageId)).catch(() => null); return g && g.includes("Action_Close") ? g : null; }, 5000) : null;
  out.closeSeenAt = Date.now();
  out.close = await until(async () => odoc("close").at(-1) || null);
  out.gone = await until(async () => ((await page.$(".area.chat .tabs .odoc-tab")) ? null : "gone"), 8000) || "still there";
  out.frame_gone = await until(async () => ((await page.$(`#odocs iframe[name='odoc-${key}']`)) ? null : "gone"), 5000) || "still there";
  out.active_after = await until(async () => { const a = await page.evaluate(() => activeTab); return a.startsWith("office:") ? null : a; });
  out.coordinator = await page.evaluate(() => S.coordinator);
});
await step("a pdf opens as before", async () => {
  await page.click(".area.topics .tile[data-id='doc:2']");
  out.pdf = await until(async () => posts.filter(([p]) => p === "/api/open").map(([, b]) => b).at(-1) || null);
});
out.posts = posts.map(([p, b]) => [p, b.op || b.id || ""]);
out.frameReqs = frameReqs.filter((r) => r.p.startsWith("/api/"));
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
