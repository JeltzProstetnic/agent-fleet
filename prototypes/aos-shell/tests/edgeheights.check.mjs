// CFG-1660 in a real headless Chrome (tests/test_edges_chrome.py): the owner 2026-12-22, "the right collapsible pane that has the
// calendar and tasks and the files has an issue: ctrl doesnt show the vertical divider between documents and the view above it,
// and it got way too much vertical height for the documents now, so i cant see the tasks anymre". A side column folded onto its
// edge (CFG-1580) keeps the heights the user gave its widgets, and under Ctrl its panel has the handle between two stacked widgets
// like any column on the desk. Here: What's next and Documents in the right column with his shares (2.33 : 0.017), the column
// folded onto the right edge, its strip clicked (pinned open); measured: both widgets' heights, then Ctrl's handles.
// Prints one JSON line. Usage: node tests/edgeheights.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-edgeheights-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1600, height: 1000 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const out = { errors };
out.setup = {
  mode: await post("/api/mosaic", { mode: "columns" }),
  layout: await post("/api/layout", { sides: { next: "right", topics: "right" }, heights: { next: 2.33, topics: 0.017 } }),
  fold: await post("/api/edges", { op: "fold", col: "right", edge: "right" }),
};
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await page.waitForTimeout(800);
const strip = await page.evaluate(() => { const e = document.querySelector("#edges .egroup[data-edge='right'] .estrip");
  if (!e) return null; const r = e.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; });
out.strip = !!strip;
if (strip) {
  await page.mouse.move(strip.x, strip.y); await page.waitForTimeout(500);
  await page.mouse.click(strip.x, strip.y); await page.waitForTimeout(700);   // pinned open
}
const panel = () => page.evaluate(() => {
  const p = document.querySelector("#edges .egroup[data-edge='right'] .epanel");
  const h = (k) => { const a = p?.querySelector(`:scope > .area[data-w='${k}']`); return a ? Math.round(a.getBoundingClientRect().height) : null; };
  return { open: !!p?.classList.contains("open"), holds: p ? [...p.querySelectorAll(":scope > .area[data-w]")].map((a) => a.dataset.w) : [],
    next: h("next"), topics: h("topics") };
});
out.panel = await panel();
await page.keyboard.down("Control"); await page.waitForTimeout(500);
out.handles = await page.evaluate(() => [...document.querySelectorAll("#seps .sep.h")].map((s) => [s.dataset.a, s.dataset.b]));
await page.keyboard.up("Control");
await ctx.close();
console.log(JSON.stringify(out));
