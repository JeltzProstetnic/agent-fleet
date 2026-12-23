// CFG-1728 (the owner 2026-12-23 18:03: "afos needs a fullscreen button top right, so i can fullscreen its browser tab and
// unfullscreen it"): a real button in the top right — a click puts the AFOS tab into fullscreen, a second click leaves it, and the
// button's label follows the state (also when fullscreen ends by Esc). Prints one JSON line. Usage: node tests/fullscreen.check.mjs <base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-fs-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1600, height: 900 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
const BTN = "#bar [data-tr='fullscreen']";
const state = () => page.evaluate((B) => {
  const b = document.querySelector(B), r = b?.getBoundingClientRect(), x = document.querySelector("#bar [data-tr='power']")?.getBoundingClientRect();
  return { exists: !!b, full: !!document.fullscreenElement, label: b?.getAttribute("aria-label"), nyi: b?.classList.contains("nyi") || false,
    pressed: b?.getAttribute("aria-pressed"), leftOfPower: !!(r && x && r.right <= x.left), visible: !!(r && r.width > 0) };
}, BTN);

await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(BTN, { timeout: 30000 });
out.before = await state();
await page.click(BTN);
await page.waitForFunction(() => !!document.fullscreenElement && document.querySelector("#bar [data-tr='fullscreen']").getAttribute("aria-pressed") === "true", null, { timeout: 5000 }).catch(() => {});   // the label follows on fullscreenchange, a moment later
out.on = await state();
await page.click(BTN);
await page.waitForFunction(() => !document.fullscreenElement && document.querySelector("#bar [data-tr='fullscreen']").getAttribute("aria-pressed") === "false", null, { timeout: 5000 }).catch(() => {});
out.off = await state();
await page.click(BTN);
await page.waitForFunction(() => !!document.fullscreenElement && document.querySelector("#bar [data-tr='fullscreen']").getAttribute("aria-pressed") === "true", null, { timeout: 5000 }).catch(() => {});   // the label follows on fullscreenchange, a moment later
await page.evaluate(() => document.exitFullscreen());   // as Esc does: the browser ends it, not the button
await page.waitForFunction(() => !document.fullscreenElement && document.querySelector("#bar [data-tr='fullscreen']").getAttribute("aria-pressed") === "false", null, { timeout: 5000 }).catch(() => {});
await page.waitForTimeout(200);
out.esc = await state();
console.log(JSON.stringify(out));
await ctx.close();
