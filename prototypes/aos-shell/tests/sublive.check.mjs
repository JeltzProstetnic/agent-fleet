// CFG-1381 in a real headless Chrome against a test server (tests/test_sublive_chrome.py). The DEV 2026-12-08 verbatim: "projects
// with active subproject sessions are not visible enough, i want the same golden border around the parent project but dashed
// line or some alternative." Live sessions: the Coordinator, hushed (a sub-project of work), life and kid (a sub-project
// of life); work and eMotion have none of their own. Measured on every project tile: its classes, the solid border a live
// tile draws (its inset box-shadow) and the dashed one a parent of a live sub-project draws (its ::before).
// Prints one JSON line. Usage: node tests/sublive.check.mjs <afos-base> <columns|mosaic> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-sublive-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
await fetch(base + "/api/mosaic", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ mode: layout }) });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".tile[data-id='project:work']", { timeout: 30000 });
await page.waitForSelector(".tile[data-id='project:life'].is-live", { timeout: 30000 });
await page.mouse.move(5, 1290);   // no tile hovered
await page.waitForTimeout(400);
const measure = () => page.evaluate(() => {
  const tiles = {};
  for (const t of document.querySelectorAll(".tile[data-id^='project:']")) {
    const b = getComputedStyle(t, "::before");
    tiles[t.dataset.id.slice(8)] = { subLive: t.classList.contains("sub-live"), isLive: t.classList.contains("is-live"),
      shadow: getComputedStyle(t).boxShadow, before: b.content === "none" ? null
        : { style: b.borderTopStyle, color: b.borderTopColor, width: parseFloat(b.borderTopWidth), radius: b.borderTopLeftRadius,
          inset: [b.top, b.left, b.right, b.bottom], events: b.pointerEvents } };
  }
  return { layout: S.layout.mode, tiles };
});
out.first = await measure();
// a redraw (the state poll) keeps the marks: the tiles are rebuilt and decorated again
await page.evaluate(() => render());
out.redrawn = await measure();
if (shot) await page.locator(".area.projects").screenshot({ path: shot });
console.log(JSON.stringify(out));
await ctx.close();
