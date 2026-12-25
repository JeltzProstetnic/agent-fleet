// CFG-1714 in a real headless Chrome (tests/test_tbhide_chrome.py): the bottom taskbar auto-hides like the edge panels
// (UN-133, edges.js), just vertically. At rest it is below the window; the pointer at the bottom edge brings it in after the
// panels' 300 ms, sliding over the desk (no widget moves); it stays while the Start menu it opened is open, and slides out
// 600 ms after the pointer left and the menu closed (the focus the click left on the button holds nothing); the tray's ^ pop,
// a press that began on it and a question box keep it too; keyboard focus on it brings it in at once and Tab walks along it;
// with reduced motion it does not slide. Prints one JSON line. Usage: node tests/tbhide.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-tbhide-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1600, height: 1000 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const wait = (ms) => page.waitForTimeout(ms);
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await wait(800);

const H = 1000;
const bar = () => page.evaluate(() => { const r = document.querySelector("#taskbar").getBoundingClientRect();
  return { top: Math.round(r.top), bottom: Math.round(r.bottom), h: Math.round(r.height) }; });
const boxes = () => page.evaluate(() => [...document.querySelectorAll("#desk > .col:not([hidden]) > .area[data-w], #mosaic .mcell")]
  .map((e) => { const r = e.getBoundingClientRect(); return [e.dataset.w, Math.round(r.x), Math.round(r.y), Math.round(r.width), Math.round(r.height)].join(","); }));
const lowest = () => page.evaluate(() => Math.max(...[...document.querySelectorAll("#desk > .col:not([hidden]) > .area[data-w], #mosaic .mcell")]
  .map((e) => e.getBoundingClientRect().bottom)));
const away = () => page.mouse.move(800, 500);
const out = { errors };

// 1. at rest: below the window; the widgets reach down past where the 48 px bar used to start
await away(); await wait(1200);
out.rest = await bar();
out.restHidden = out.rest.top >= H - 1;
out.lowest = Math.round(await lowest());
const before = await boxes();

// 2. the pointer at the bottom edge: still hidden at 150 ms, fully in by 800 ms; nothing on the desk moved
await page.mouse.move(800, H - 1);
await wait(150);
out.at150 = await bar();
await wait(650);
out.at800 = await bar();
out.unmoved = JSON.stringify(before) === JSON.stringify(await boxes());

// 3. the Start menu it opened keeps it while the pointer is away
await page.mouse.move(800, H - 24);   // onto the bar itself
await page.click("#tb-start");
await wait(200);
out.startOpen = await page.evaluate(() => !document.querySelector("#startmenu").hidden);
await away(); await wait(1300);
out.withMenu = await bar();

// 4. the menu closed, the pointer away: still in at 250 ms, out by 1200 ms (600 ms + the slide)
await page.keyboard.press("Escape");   // the Start button keeps the focus the click gave it: a pointer's focus holds nothing
out.menuClosed = await page.evaluate(() => document.querySelector("#startmenu").hidden);
await wait(250);
out.after250 = await bar();
await wait(950);
out.after1200 = await bar();

const bringIn = async () => { await page.mouse.move(800, H - 1); await wait(800); await page.mouse.move(800, H - 24); };
const awayFor = async (ms) => { await away(); await wait(ms); return bar(); };

// 4b. the tray's "^" pop (redrawn, not hidden, when it closes) keeps it while open, and lets it go once closed
await bringIn();
await page.click("#tb-overflow");
await wait(150);
out.trayOpen = await page.evaluate(() => !!document.querySelector("#taskbar .tb-overflow-pop:not([hidden])"));
out.withTray = await awayFor(1300);
await page.keyboard.press("Escape");
out.trayClosed = await awayFor(1300);

// 4c. a press that began on it (a drag out of it) keeps it until the button is let go
await bringIn();
await page.mouse.down();
await page.mouse.move(800, 500, { steps: 5 });
await wait(1300);
out.pressed = await bar();
await page.mouse.up();
out.released = await awayFor(1300);

// 4d. a question box (the second-window question) keeps it while it waits for an answer
await bringIn();
await page.evaluate(() => { window.__ans = dupAsk("A second window?"); });
out.askOpen = await page.evaluate(() => !document.querySelector("#askdup").hidden);
out.withAsk = await awayFor(1300);
await page.keyboard.press("Escape");
out.askClosed = await awayFor(1300);

// 5. keyboard focus on the Start button brings it in at once; focus leaving lets it go again
await page.evaluate(() => document.activeElement?.blur?.());
await page.evaluate(() => document.querySelector("#tb-start").focus());
await wait(300);
out.focused = await bar();
await page.keyboard.press("Tab");   // Tab walks on along the bar: it stays in
await wait(1300);
out.tabbed = { ...(await bar()), inBar: await page.evaluate(() => !!document.activeElement?.closest("#taskbar")) };
await page.evaluate(() => document.activeElement?.blur?.());
await wait(1200);
out.blurred = await bar();

// 6. reduced motion: no slide
await page.emulateMedia({ reducedMotion: "reduce" });
await wait(100);
out.reducedDuration = await page.evaluate(() => getComputedStyle(document.querySelector("#taskbar")).transitionDuration);
await page.emulateMedia({ reducedMotion: "no-preference" });
await wait(100);
out.normalDuration = await page.evaluate(() => getComputedStyle(document.querySelector("#taskbar")).transitionDuration);

console.log(JSON.stringify(out));
await ctx.close();
