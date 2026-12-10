// The page while app.js is still loading (it is the last script and defines $): no script loaded before it may throw.
// Measured 2026-12-05: under a loaded box the full suite saw "$ is not defined" — autocls-ui.js starts a 250 ms tick at
// load that calls $(…), and app.js had not run yet. Here app.js is held back 1.5 s so every early timer fires first.
// Usage: node tests/loadorder.check.mjs <afos-base>   → prints one JSON line {errors: [...]}
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-loadorder-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1600, height: 900 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
await page.route("**/app.js", async (route) => { await new Promise((r) => setTimeout(r, 1500)); await route.continue(); });
await page.goto(base + "/", { waitUntil: "load" });
await page.waitForTimeout(1500);
console.log(JSON.stringify({ errors, appLoaded: await page.evaluate(() => typeof $ === "function") }));
await ctx.close();
