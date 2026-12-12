// CFG-1451 in a real headless Chrome (tests/test_endtab_chrome.py). The user 2026-12-11: "click on close on a session tab should end
// the session, not kill the window. and the user should be asked: do you want to end this session yes no"; "on yes the x should go
// red and blink and on repeated click a messagebox telling user "session is already shutting down, interrupt shutdown yes no"."
// Against a test server whose fleet-session.sh is a stub (its `stop` blocks until a go-file this script writes): the × asks; No
// changes nothing; Yes makes the × red and blinking, kept across a reload; a further click asks about interrupting; Yes stops it
// (the × back to normal, the tab stays); an end that completes takes the tab away — in a chat widget too. Nothing is typed into
// any session. Prints one JSON line. Usage: node tests/endtab.check.mjs <afos-base> <stub-dir> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync, writeFileSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, stub, shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_HEADLESS_CHROME ||
  join(homedir(), ".cache/ms-playwright/chromium_headless_shell-1200/chrome-headless-shell-linux64/chrome-headless-shell");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-endtab-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 }, args: ["--window-size=2200,1100"] });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
page.on("crash", () => errors.push("the page's renderer crashed"));
page.on("console", (m) => { if (m.type() === "error" && !m.text().includes("Content Security Policy")) errors.push("console: " + m.text().slice(0, 200)); });
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });

const X = ".area.chat .tabs .tab[data-tab='alpha'] .x";
const TAB = ".area.chat .tabs .tab[data-tab='alpha']";
const xState = () => page.evaluate((sel) => {
  const x = document.querySelector(sel);
  if (!x) return { present: false };
  const cs = getComputedStyle(x);
  return { present: true, ending: x.classList.contains("ending"), title: x.title, color: cs.color, animation: cs.animationName };
}, X);
const dialog = async () => {
  await page.waitForSelector("#askdup:not([hidden]) .dupq", { timeout: 10000 });
  return page.evaluate(() => document.querySelector("#askdup .dupq").textContent);
};
const dialogHidden = () => page.evaluate(() => { const d = document.querySelector("#askdup"); return !d || d.hidden; });
const jobState = () => page.evaluate(() => FS?.ending?.alpha?.state ?? null);

await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(TAB, { timeout: 30000 });   // alpha's tab comes by itself: a live session
out.before = await xState();

// 1. the × asks; No changes nothing
await page.click(X);
out.q1 = await dialog();
await page.click("#askdup .dup-no");
await page.waitForTimeout(500);
out.afterNo = { ...(await xState()), dialogHidden: await dialogHidden(), job: await jobState() };

// 2. Yes → the × red and blinking at once, the job running on the server
await page.click(X);
await dialog();
await page.click("#askdup .dup-yes");
await page.waitForSelector(X + ".ending", { timeout: 5000 });
out.afterYes = await xState();
await page.waitForFunction(() => FS?.ending?.alpha?.state === "running", null, { timeout: 20000 });
out.jobRunning = await jobState();

// 3. a reload keeps it: the state is the server's, not the page's
await page.reload({ waitUntil: "domcontentloaded" });
await page.waitForSelector(TAB, { timeout: 30000 });
await page.waitForSelector(X + ".ending", { timeout: 15000 });
out.afterReload = await xState();

// 4. a further click asks about interrupting; No leaves it shutting down
await page.click(X);
out.q2 = await dialog();
await page.click("#askdup .dup-no");
await page.waitForTimeout(500);
out.afterNo2 = { ...(await xState()), job: await jobState() };

// 5. Yes → the interrupt; the stub's interrupt ends the blocked stop (rc 4, as a driver ended under fleet-session's feet)
await page.click(X);
await dialog();
await page.click("#askdup .dup-yes");
await page.waitForFunction(() => FS?.ending?.alpha?.state === "interrupted", null, { timeout: 30000 });
await page.waitForFunction((sel) => { const x = document.querySelector(sel); return x && !x.classList.contains("ending"); }, X, { timeout: 10000 });
out.afterInterrupt = { ...(await xState()), job: await jobState(), toast: await page.evaluate(() => document.querySelector("#toast")?.textContent || "") };

// 6. end again from a chat widget holding alpha (an automatic tab a widget holds leaves the chat's row, CFG-1455): its × asks and
// blinks there too; the end completes → the tab is gone from the widget and does not come back to the row
await page.evaluate(async () => { const r = await api("/api/empty", { op: "add" }); await load();
  const f = await api("/api/widget", { op: "fill", id: r.id, key: "chat", ...placed(r.id) }); await load();
  chatwSet(f.key, { tabs: ["alpha"], active: "alpha" }); });
const WX = ".area.chatw .tabs .tab[data-tab='alpha'] .x";
await page.waitForSelector(WX, { timeout: 10000 });
// The steps below are spaced as a person's clicks are. Scripted back to back they crashed the renderer (full Chrome and the
// headless shell alike, 2026-12-12, every run): load() redraws the desk through document.startViewTransition(render), and a
// second redraw (chatwSet → render) landing inside that transition, followed by the tab close's redraw, took Blink down on
// its next paint — a page issue of its own (not the ×'s): the same sequence crashes the untouched tree before this change, and
// a 1 s gap between the redraws is enough to avoid it.
await page.waitForTimeout(1000);
out.widgetBefore = { rowTab: !!(await page.$(TAB)), title: await page.evaluate((s) => document.querySelector(s).title, WX) };
// the Coordinator's session (Home) in a widget: its × only leaves the widget — no question, nothing ended
await page.evaluate(() => chatwSet(chatwIds()[0], { tabs: ["cfg-agent-fleet", "alpha"], active: "alpha" }));
const HX = ".area.chatw .tabs .tab[data-tab='cfg-agent-fleet'] .x";
await page.waitForSelector(HX, { timeout: 10000 });
await page.waitForTimeout(1000);
out.homeX = { title: await page.evaluate((s) => document.querySelector(s).title, HX) };
await page.evaluate((s) => document.querySelector(s).click(), HX);   // a DOM click: the widget is redrawn with every poll, so a real click's stability wait can miss it
await page.waitForFunction((s) => !document.querySelector(s), HX, { timeout: 10000 });
out.homeX.dialog = !(await dialogHidden());
out.homeX.job = await page.evaluate(() => FS?.ending?.["cfg-agent-fleet"] ?? null);
await page.waitForTimeout(1000);
await page.click(WX);
out.q3 = await dialog();
await page.click("#askdup .dup-yes");
await page.waitForSelector(WX + ".ending", { timeout: 5000 });
out.widgetEnding = await page.evaluate((s) => { const x = document.querySelector(s); const cs = getComputedStyle(x);
  return { ending: x.classList.contains("ending"), title: x.title, color: cs.color, animation: cs.animationName }; }, WX);
await page.waitForFunction(() => FS?.ending?.alpha?.state === "running", null, { timeout: 20000 });
if (shot) await page.screenshot({ path: shot, fullPage: false });
writeFileSync(join(stub, "stop.go.2"), "");   // the driver reports the pid gone
await page.waitForFunction(() => FS?.ending?.alpha?.state === "done", null, { timeout: 30000 });
await page.waitForFunction(() => !document.querySelector(".area.chat .tabs .tab[data-tab='alpha']") && !document.querySelector(".area.chatw .tabs .tab[data-tab='alpha']"), null, { timeout: 15000 });
out.afterDone = { tab: !!(await page.$(TAB)), widgetTab: !!(await page.$(".area.chatw .tabs .tab[data-tab='alpha']")),
  toast: await page.evaluate(() => document.querySelector("#toast")?.textContent || ""), closed: await page.evaluate(() => JSON.parse(JSON.stringify(closed))) };
await page.waitForTimeout(6000);   // a poll later (the stub still lists alpha): the tab stays away — it was closed for this session id
out.afterPoll = { tab: !!(await page.$(TAB)) };
console.log(JSON.stringify(out));
await ctx.close();
