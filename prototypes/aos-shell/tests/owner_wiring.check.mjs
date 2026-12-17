// CFG-1496 in a real headless Chrome, offline (tests/test_lab_wiring_chrome.py): the lab's desktop as the owner had it — the brain on the
// right, the wiring widget closed, an empty widget at the bottom of the left column — read by AFOS: the wiring widget sits in that
// empty widget's place and shows the newest wiring diagram, its tabs newest first. Prints one JSON line.
// Usage: node tests/owner_wiring.check.mjs <afos-base> <wall-base> [shot-path]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, wall, shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_HEADLESS_CHROME ||
  join(homedir(), ".cache/ms-playwright/chromium_headless_shell-1200/chrome-headless-shell-linux64/chrome-headless-shell");
const { chromium } = await import(pc);
const W = 1600, H = 1000;
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-wiring-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, args: [`--window-size=${W},${H}`], viewport: { width: W, height: H } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 300)));
const until = async (fn, ms = 20000) => { const t0 = Date.now(); for (;;) { const v = await fn(); if (v) return v; if (Date.now() - t0 > ms) return v; await page.waitForTimeout(150); } };
const out = { errors, wall };

try {
  await page.goto(base + "/", { waitUntil: "domcontentloaded" });
  await page.waitForSelector(".area.lab[data-w^='lab-wiring-'] iframe.labframe", { timeout: 30000 });
  await page.waitForTimeout(600);
  // where every widget of the left column sits, top to bottom; the wiring's place, head, tabs, frame
  out.left = await page.$$eval("#col-left > .area[data-w]", (as) => as.map((a) => a.dataset.w));
  out.right = await page.$$eval("#col-right > .area[data-w]", (as) => as.map((a) => a.dataset.w));
  out.empties = await page.$$eval("#desk .area.empty", (as) => as.map((a) => a.dataset.w));
  out.wiring = await page.evaluate(() => {
    const a = document.querySelector(".area.lab[data-w^='lab-wiring-']");
    if (!a) return null;
    const col = a.parentElement, r = a.getBoundingClientRect();
    return { key: a.dataset.w, col: col.id, index: [...col.querySelectorAll(":scope > .area")].indexOf(a), n: col.querySelectorAll(":scope > .area").length,
      head: a.querySelector(".labhead")?.textContent || null, tabs: [...a.querySelectorAll(".labtabs button")].map((b) => ({ text: b.textContent, on: b.classList.contains("on") })),
      src: a.querySelector("iframe.labframe")?.getAttribute("src") || null, rect: { x: Math.round(r.x), y: Math.round(r.y), w: Math.round(r.width), h: Math.round(r.height) } };
  });
  const h = await page.$(".area.lab[data-w^='lab-wiring-'] iframe.labframe");
  const f = h ? await h.contentFrame() : null;
  out.viewer = await until(() => (f ? f.evaluate(() => window.viewerName).catch(() => null) : null));
  out.stored = await page.evaluate(async () => { const s = await (await fetch("/api/state")).json(); return { widgets: s.lab.widgets, empty: s.layout.empty, order: s.layout.order }; });
  if (shot) await page.screenshot({ path: shot });
} catch (e) {
  out.fatal = String(e.message || e).slice(0, 400);
}
await ctx.close();
console.log(JSON.stringify(out));
