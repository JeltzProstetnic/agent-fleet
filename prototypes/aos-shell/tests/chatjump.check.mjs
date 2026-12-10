// CFG-1372 in a real headless Chrome against tests/test_chathead_chrome.py's offline test server (his bookmarks bar from a
// fixture Bookmarks file). The DEV 2026-12-08 verbatim: "hovering over the coordinator title area uncovering the favorites link
// makes the chat ui jump due to a few pixels height difference. use the upper of the two values to make this go away."
// Measured before the hover, while hovering (the bookmarks bar in the title's place) and after leaving: the header's height,
// the top of the chat below it (its tab row, its log, its input bar) and the bookmarks bar's own height.
// Prints one JSON line. Usage: node tests/chatjump.check.mjs <afos-base> <columns|mosaic> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-chatjump-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
await fetch(base + "/api/mosaic", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ mode: layout }) });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat > h2 .bmbar", { state: "attached", timeout: 30000 });   // hidden until hovered
await page.waitForFunction(() => APPS.favourites.length > 0 && document.querySelector(".area.chat > h2 .bmbar .bmitem"), null, { timeout: 15000 });
await page.mouse.move(5, 1090);
await page.waitForTimeout(300);
const HEAD = ".area.chat > h2";
const measure = () => page.evaluate((head) => {
  const h = document.querySelector(head), area = h.closest(".area"), r = (s) => area.querySelector(s)?.getBoundingClientRect().top ?? null;
  const bar = h.querySelector(".bmbar");
  return { layout: S.layout.mode, h2: h.getBoundingClientRect().height, h2Top: h.getBoundingClientRect().top, tabs: r(".tabs"), log: r("#chat-log"),
    input: r(".chatbar"), title: getComputedStyle(h.querySelector(".ctitle")).display, bar: getComputedStyle(bar).display,
    barH: bar.getBoundingClientRect().height };
}, HEAD);
out.before = await measure();
await page.hover(HEAD, { position: { x: 30, y: 6 } });   // where the word is, as the user does
await page.waitForTimeout(250);
out.hover = await measure();
if (shot) await page.locator(".area.chat").screenshot({ path: shot });
await page.mouse.move(5, 1090);
await page.waitForTimeout(250);
out.after = await measure();
console.log(JSON.stringify(out));
await ctx.close();
