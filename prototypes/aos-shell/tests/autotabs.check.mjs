// CFG-1333 (UN-118, UN-130) in a real headless Chrome against a test server (tests/test_autotabs_chrome.py): a chat tab appears
// by itself for every live session and every project with a running tmux job — without stealing focus; closing such a tab
// hides it until that project's next session (a new pid / session id) or a new job key, across a reload; a hand-opened tab
// of a quiet project behaves as today; clicking an automatic tab adopts it. The server's fleet-state is passed through, and
// later edited on the way (a new job, a new session id) — nothing is typed into any session.
// Prints one JSON line. Usage: node tests/autotabs.check.mjs <afos-base> <columns|mosaic> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-autotabs-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
let edit = null;   // (fleet-state json) => json: what the fleet looks like now — a new job, a new session
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
await page.route("**/api/fleet-state", async (r) => {
  // a poll the page dropped mid-flight (navigation, the next poll) disposes its response: that poll is simply gone —
  // never a test failure (it read "Response has been disposed" once in three runs, 2026-12-07)
  let j;
  try { j = await (await r.fetch()).json(); } catch { try { await r.abort(); } catch {} return; }
  try { await r.fulfill({ json: edit ? edit(j) : j }); } catch {}
});
const api = async (path) => (await fetch(base + path)).json();
await fetch(base + "/api/mosaic", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ mode: layout }) });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs .tab[data-tab='life']", { timeout: 30000 });   // the tabs come with the fleet-state poll
await page.waitForSelector(".area.chat .tabs .tab[data-tab='lab']", { timeout: 15000 });
await page.waitForTimeout(400);
out.layout = await page.evaluate(() => S.layout.mode);
const tabsNow = async () => {
  const st = await page.evaluate(() => ({
    tabs: [...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].map((t) => t.dataset.tab),
    auto: [...document.querySelectorAll(".area.chat .tabs .tab[data-auto]")].map((t) => t.dataset.tab),
    onTab: document.querySelector(".area.chat .tabs .tab.on")?.dataset.tab || null, activeTab,
    titles: Object.fromEntries([...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].map((t) => [t.dataset.tab, t.title])),
    dots: Object.fromEntries([...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].map((t) => [t.dataset.tab, [...t.querySelector(".dot").classList].filter((c) => c !== "dot")[0] || null])),
    bgBadges: Object.fromEntries([...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].map((t) => [t.dataset.tab, t.querySelector(".tbg")?.textContent || null])),
  }));
  const d = (await api("/api/state")).desktops;
  return { ...st, handTabs: d.tabs, closed: d.closed };
};
out.first = await tabsNow();
out.first.secretConfidential = (await api("/api/session/secret")).confidential === true;
if (shot) await page.screenshot({ path: shot });
// closing lab's tab (× on it): gone, and the desktop remembers the job that ran
await page.click(".area.chat .tabs .tab[data-tab='lab'] .x");
await page.waitForFunction(() => !document.querySelector(".area.chat .tabs .tab[data-tab='lab']"), null, { timeout: 10000 });
await page.waitForTimeout(300);
out.closedCru = await tabsNow();
// a reload: the memory is the desktop's, not the page's
await page.reload({ waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs .tab[data-tab='life']", { timeout: 30000 });
await page.waitForTimeout(600);
out.reloaded = await tabsNow();
// a job the memory has not seen: the tab is back
edit = (j) => { j.background.lab.jobs.push({ ...j.background.lab.jobs[0], key: "lane2@9999", label: "lab second lane", started: 9999 }); return j; };
await page.waitForSelector(".area.chat .tabs .tab[data-tab='lab']", { timeout: 15000 });
await page.waitForTimeout(300);
out.newJob = await tabsNow();
// life's × — a LIVE session — asks before anything (CFG-1451: the × ENDS a live session, it never only hides its tab); No keeps it
await page.click(".area.chat .tabs .tab[data-tab='life'] .x");
await page.waitForSelector("#askdup:not([hidden]) .dupq", { timeout: 10000 });
out.lifeAsked = await page.evaluate(() => document.querySelector("#askdup .dupq").textContent);
await page.click("#askdup .dup-no");
await page.waitForTimeout(300);
out.lifeNo = await tabsNow();
// its tab goes once the session has exited (app.js tabGone → hideTab): hidden while this session (pid 31, session id s-31) is
// still listed; a new session id brings it back
await page.evaluate(() => hideTab("life"));
await page.waitForFunction(() => !document.querySelector(".area.chat .tabs .tab[data-tab='life']"), null, { timeout: 10000 });
await page.waitForTimeout(300);
out.closedLife = await tabsNow();
await page.waitForTimeout(5500);   // one more poll with the same session
out.sameSession = await tabsNow();
edit = (j) => { j.background.lab.jobs.push({ ...j.background.lab.jobs[0], key: "lane2@9999", label: "lab second lane", started: 9999 }); j.sessions.life.sid = "31:s-31b"; return j; };
await page.waitForSelector(".area.chat .tabs .tab[data-tab='life']", { timeout: 15000 });
await page.waitForTimeout(300);
out.newSession = await tabsNow();
// a hand-opened tab of a quiet project: opened from its tile, closed for good
out.quiet = {};
await page.click(".tile[data-id='project:quiet']");
await page.waitForSelector(".area.chat .tabs .tab[data-tab='quiet']", { timeout: 15000 });
await page.waitForTimeout(400);
out.quiet.opened = await tabsNow();
await page.click(".area.chat .tabs .tab[data-tab='quiet'] .x");
await page.waitForFunction(() => !document.querySelector(".area.chat .tabs .tab[data-tab='quiet']"), null, { timeout: 10000 });
await page.waitForTimeout(400);
out.quiet.closed = await tabsNow();
// clicking an automatic tab adopts it as a hand tab — on its name (the middle of a live tab is its ↻ loop button, which stops the click)
await page.click(".area.chat .tabs .tab[data-tab='pilot'] > span:nth-of-type(2)");
await page.waitForFunction(() => activeTab === "pilot", null, { timeout: 10000 });
await page.waitForTimeout(400);
out.adopted = await tabsNow();
console.log(JSON.stringify(out));
await ctx.close();
