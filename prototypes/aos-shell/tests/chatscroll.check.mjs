// CFG-1323 in a real headless Chrome (tests/test_chatscroll_chrome.py): a session with a long log and an open question. The
// user scrolls up to read; a full redraw of the desk (render(), as the 60-s state check does whenever something changed) must
// keep where he reads — before the fix it jumped to the end ("every half minute or so the console auto jumped to the end").
// A user already at the end stays at the end. Prints one JSON line. Usage: node tests/chatscroll.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, mode = "chat", layout = "columns"] = process.argv.slice(2);   // mode: chat or console (the expert view); layout: columns or mosaic
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-chatscroll-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
if (mode === "console") await page.addInitScript(() => { try { localStorage.setItem("aos.expert", "1"); } catch {} });   // not in sandboxed frames
await page.addInitScript(() => {   // every scrollTop write on the log, with where it came from (the live probe's recorder)
  window.__writes = [];
  const d = Object.getOwnPropertyDescriptor(Element.prototype, "scrollTop");
  Object.defineProperty(Element.prototype, "scrollTop", { get: d.get, set(v) {
    if (this.id === "chat-log") window.__writes.push({ v: Math.round(v), conn: this.isConnected, stack: (new Error().stack || "").split("\n").slice(2, 5).map((s) => s.trim().replace(/https?:\/\/[^/]+/, "")).join(" | ") });
    return d.set.call(this, v);
  } });
});
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
await fetch(base + "/api/mosaic", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ mode: layout }) });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".tile[data-id='project:waity']", { timeout: 30000 });
await page.click(".tile[data-id='project:waity']");
await page.waitForSelector("#chat-log .qcard", { timeout: 15000 });   // its log is in, with the question card at the end
await page.waitForTimeout(500);
const pos = () => page.evaluate(() => { const l = document.querySelector("#chat-log");
  return { top: Math.round(l.scrollTop), max: Math.round(l.scrollHeight - l.clientHeight) }; });
const redraw = () => page.evaluate(() => new Promise((r) => { render(); requestAnimationFrame(() => requestAnimationFrame(r)); }));
const out = { errors, mode, layout: await page.evaluate(() => S.layout.mode), consoleView: await page.evaluate(() => !!document.querySelector("#chat-log .console")) };
out.scrollable = await pos();
// reading further up: 300 px from the top
await page.evaluate(() => { document.querySelector("#chat-log").scrollTop = 300; });
out.readingBefore = await pos();
await page.evaluate(() => { window.__writes = []; });
await redraw();
out.readingAfter = await pos();
out.renderWrites = await page.evaluate(() => window.__writes.slice());
// the page's own redraw paths: load() (a View Transition around render), the 20/30-s refreshers, the 4-s tab refresh
const settle = () => page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
for (const [name, call] of [["load", "await load()"], ["loadQuiet", "lastSig = ''; await load(true)"], ["loadServices", "await loadServices()"],
  ["loadApps", "await loadApps()"], ["refreshTab", "await refreshTab()"]]) {
  await page.evaluate(() => { document.querySelector("#chat-log").scrollTop = 300; });
  await page.evaluate(`(async () => { ${call}; })()`);
  await page.waitForTimeout(400); await settle();
  out["after_" + name] = await pos();
}
// at the end: stays at the end
await page.evaluate(() => { const l = document.querySelector("#chat-log"); l.scrollTop = l.scrollHeight; });
out.endBefore = await pos();
await redraw();
out.endAfter = await pos();
await ctx.close();
console.log(JSON.stringify(out));
