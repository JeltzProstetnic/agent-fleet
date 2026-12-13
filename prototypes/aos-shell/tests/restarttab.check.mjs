// CFG-1477 in a real headless Chrome (tests/test_restarttab_chrome.py). The user 2026-12-12 ~18:26: "the x blinking red and "this
// session is shutting down" is wrong for a session that is clearing and restarting, should be yellow loop circle blinking, "this
// session is restarting for fresh context" and the x stays gray"; 18:30: "not A yellow loop circle. THE loop circle thats already
// in the tab button should blink".
// Against a test server whose follow dir holds a live cls-restart driver marker for alpha (the caretaker's restart; the "driver" is
// the pytest process) until the go-file `restart.done` is written by this script: alpha's own ↻ is yellow and blinking, titled
// with the user's sentence; its × stays gray and still; a click on either types nothing and asks nothing; a chat widget's × the
// same; once the marker is gone the ↻ and the × are back to normal. Prints one JSON line.
// Usage: node tests/restarttab.check.mjs <afos-base> <stub-dir> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync, rmSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, stub, shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_HEADLESS_CHROME ||
  join(homedir(), ".cache/ms-playwright/chromium_headless_shell-1200/chrome-headless-shell-linux64/chrome-headless-shell");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-restarttab-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 }, args: ["--window-size=2200,1100"] });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
page.on("crash", () => errors.push("the page's renderer crashed"));
page.on("console", (m) => { if (m.type() === "error" && !m.text().includes("Content Security Policy")) errors.push("console: " + m.text().slice(0, 200)); });
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });

const TAB = ".area.chat .tabs .tab[data-tab='alpha']";
const X = TAB + " .x", LOOP = TAB + " .tloop";
const look = (sel) => page.evaluate((s) => {
  const e = document.querySelector(s);
  if (!e) return { present: false };
  const cs = getComputedStyle(e);
  return { present: true, cls: e.className, title: e.title, color: cs.color, animation: cs.animationName };
}, sel);
const dialogShown = () => page.evaluate(() => { const d = document.querySelector("#askdup"); return !!d && !d.hidden; });
const toastText = () => page.evaluate(() => document.querySelector("#toast")?.textContent || "");

await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(TAB, { timeout: 30000 });
await page.waitForSelector(LOOP + ".restarting", { timeout: 20000 });
out.loop = await look(LOOP);
out.x = await look(X);
if (shot) await page.screenshot({ path: shot, clip: await page.evaluate((s) => { const r = document.querySelector(s).getBoundingClientRect();
  return { x: Math.max(0, r.left - 20), y: Math.max(0, r.top - 10), width: r.width + 40, height: r.height + 20 }; }, TAB) });

// a click on the blinking ↻ types nothing (a `loop` line now would void the restart's shutdown) — it says why
await page.click(LOOP);
await page.waitForTimeout(800);
out.loopClick = { toast: await toastText(), dialog: await dialogShown() };
// a click on the gray × asks nothing and ends nothing meanwhile — it says why
await page.click(X);
await page.waitForTimeout(800);
out.xClick = { toast: await toastText(), dialog: await dialogShown(), job: await page.evaluate(() => FS?.ending?.alpha ?? null) };
await page.mouse.move(5, 1090);   // off every tab: a hovered × is coloured by its :hover rule, not by its state

// a chat widget holding alpha: its × stays gray too, titled with the restart
await page.evaluate(async () => { const r = await api("/api/empty", { op: "add" }); await load();
  const f = await api("/api/widget", { op: "fill", id: r.id, key: "chat", ...placed(r.id) }); await load();
  chatwSet(f.key, { tabs: ["alpha"], active: "alpha" }); });
const WX = ".area.chatw .tabs .tab[data-tab='alpha'] .x";
await page.waitForSelector(WX, { timeout: 10000 });
await page.waitForTimeout(1000);   // spaced as a person's clicks are (endtab.check.mjs: back-to-back redraws crash Blink)
out.widgetX = await look(WX);

// the restart is done (startup in, the driver gone): back to normal — the widget's × first, then the chat's row (the tab comes
// back there once no widget holds it)
rmSync(join(stub, "follow", "driver.21"), { force: true });
await page.waitForFunction((s) => /end this session/.test(document.querySelector(s)?.title || ""), WX, { timeout: 20000 });
out.widgetAfter = await look(WX);
await page.waitForTimeout(1000);
await page.evaluate(() => chatwSet(chatwIds()[0], { tabs: [], active: null }));
await page.waitForSelector(TAB, { timeout: 15000 });
await page.waitForFunction((s) => { const e = document.querySelector(s); return e && !e.classList.contains("restarting"); }, LOOP, { timeout: 20000 });
out.afterLoop = await look(LOOP);
out.afterX = await look(X);
console.log(JSON.stringify(out));
await ctx.close();
