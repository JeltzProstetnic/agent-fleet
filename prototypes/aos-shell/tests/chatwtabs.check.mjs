// CFG-1494 follow-up in a real headless Chrome (tests/test_chatwtabs_chrome.py), on tests/test_qpin_chrome.py's offline test server:
// the owner's desk after the release — an adopted pane's tab (alpha, a live session) held by chat widget chatw-1 while the desktop's
// tab list still named it beside another tab — showed alpha in the chat's row AND in the widget. The server repairs the list at
// the read; the page must not bring alpha back into the row as an automatic tab (a live session's) while the widget holds it, not
// over the polls, not over a reload. Prints one JSON line. Usage: node tests/chatwtabs.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-chatwtabs-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 300)));
const state = async () => (await fetch(base + "/api/state")).json();
const wait = (ms) => page.waitForTimeout(ms);
const ready = async () => { await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 }); await wait(900); };
const look = () => page.evaluate(() => ({
  strip: [...document.querySelectorAll(".area.chat .tabs > .tab[data-tab]")].map((t) => t.dataset.tab), active: activeTab, hand: [...tabs],
  widgets: [...document.querySelectorAll("#desk .area.chatw[data-w]")].map((a) => ({ key: a.dataset.w,
    tabs: [...a.querySelectorAll(".chatw-tabs > .tab[data-tab]")].map((t) => t.dataset.tab), on: a.querySelector(".chatw-tabs > .tab.on[data-tab]")?.dataset.tab || null })),
}));
try {
  await page.goto(base + "/", { waitUntil: "domcontentloaded" });
  await ready();
  out.first = { ...(await look()), stored: (await state()).desktops.tabs };
  await page.evaluate(() => loadFS());   // the fleet-state poll with its automatic tabs, now
  await wait(6500);                      // and the polls of the next seconds (the tab refresh, the fleet state again)
  out.later = { ...(await look()), stored: (await state()).desktops.tabs };
  await page.reload({ waitUntil: "domcontentloaded" });
  await ready();
  await wait(1500);
  out.reload = { ...(await look()), stored: (await state()).desktops.tabs, chatw: (await state()).chatw };
} catch (e) {
  out.fatal = String(e.message || e).slice(0, 400);
}
await ctx.close();
console.log(JSON.stringify(out));
