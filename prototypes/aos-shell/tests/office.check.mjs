// LibreOffice docked like the browser (CFG-1348) in a real Chromium, offline: the pytest side runs AFOS with a fake Windows
// helper (no LibreOffice, no file of his) and two recent documents. A click on an office document in the Documents widget asks
// AFOS to open it in LibreOffice (POST /api/office open) and gives it a button in the chat's tab row (document icon + 3 letters,
// the full name in the tooltip); its tab shows the slot between the tab row and the chat input, and AFOS places the window
// there (POST /api/office show: the slot in CSS px, the inner size, devicePixelRatio); another tab hides it; × asks LibreOffice
// to close it; a window that is gone takes its button and the chat goes back to the Coordinator. A pdf opens as before.
// Env: AOS_OFFICE_BASE. Prints one JSON line; exit 0.
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const base = process.env.AOS_OFFICE_BASE;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const errors = [], out = {}, posts = [];
const step = async (name, f) => { try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 400)}`); } };
const until = async (f, ms = 8000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await sleep(100); } };

const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-office-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
page.on("pageerror", (e) => errors.push("page: " + String(e.message || e).slice(0, 200)));
page.on("request", (q) => { const p = new URL(q.url()).pathname; if (q.method() === "POST" && ["/api/office", "/api/open", "/api/chat"].includes(p)) posts.push([p, JSON.parse(q.postData() || "{}")]); });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.topics .tile[data-id='doc:1']", { timeout: 30000 });
const office = (op) => posts.filter(([p, b]) => p === "/api/office" && b.op === op).map(([, b]) => b);

await step("a click on an office document: LibreOffice, a button, its slot", async () => {
  await page.click(".area.topics .tile[data-id='doc:1']");
  out.opened = await until(async () => office("open")[0] || null);
  out.active = await until(async () => { const a = await page.evaluate(() => activeTab); return a.startsWith("office:") ? a : null; });
  out.button = await until(async () => page.$eval(".area.chat .tabs .doc-tab", (b) => ({ key: b.dataset.doc, label: b.querySelector(".tname").textContent,
    title: b.title, icon: !!b.querySelector("svg"), on: b.classList.contains("on") })).catch(() => null));
  out.show = await until(async () => office("show").at(-1) || null, 10000);
  out.layout = await page.evaluate(() => { const s = document.querySelector(".area.chat .dockslot")?.getBoundingClientRect();
    const b = document.querySelector(".area.chat .chatbar")?.getBoundingClientRect();
    return s && b ? { slot: { left: s.left, top: s.top, width: s.width, height: s.height }, bar_top: b.top } : null; });
});
await step("the line below a document names it", async () => {
  await page.fill(".area.chat .chat.site #chat-in", "summarize this");
  await page.press(".area.chat .chat.site #chat-in", "Enter");
  out.chat = await until(async () => posts.filter(([p]) => p === "/api/chat").map(([, b]) => b).at(-1) || null);
});
await step("another tab hides it; its button brings it back", async () => {
  await page.evaluate(() => openTab(S.coordinator));
  out.hide = await until(async () => office("hide").at(-1) || null);
  const n = office("show").length;
  await page.click(".area.chat .tabs .doc-tab");
  out.show_again = await until(async () => (office("show").length > n ? office("show").at(-1) : null));
});
await step("× asks LibreOffice to close it; the window gone takes the button", async () => {
  await page.click(".area.chat .tabs .doc-tab .x");
  out.close = await until(async () => office("close").at(-1) || null);
  out.gone = await until(async () => ((await page.$(".area.chat .tabs .doc-tab")) ? null : "gone"), 8000) || "still there";
  out.active_after = await until(async () => { const a = await page.evaluate(() => activeTab); return a.startsWith("office:") ? null : a; });
  out.coordinator = await page.evaluate(() => S.coordinator);
});
await step("a pdf opens as before", async () => {
  await page.click(".area.topics .tile[data-id='doc:2']");
  out.pdf = await until(async () => posts.filter(([p]) => p === "/api/open").map(([, b]) => b).at(-1) || null);
});
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
