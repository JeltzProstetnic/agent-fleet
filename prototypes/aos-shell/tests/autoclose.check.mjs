// CFG-1391 in a real headless Chrome against a test server (tests/test_autoclose_chrome.py) — the DEV 2026-12-09: "tabs
// with no live session and no background jobs like <a project> should be closed in afos (i already closed it manually)". The
// counterpart of CFG-1333's automatic tabs: a session's tab closes by itself once its project has had nothing going for the
// grace. Measured: a session that restarts (gone for a moment, back with a new session id) keeps its tab; a session that ends
// loses it after the grace, a job-only project's automatic tab too; a tab with an unsent draft stays until the draft is gone;
// the tab he is on stays until he leaves it; the Coordinator's tab is never touched. The server's fleet-state is passed
// through and edited on the way; the polls are driven by hand (loadFS) and the grace is shortened on the page
// (AutoTabs.GRACE_MS) — nothing is typed into any session.
// Prints one JSON line. Usage: node tests/autoclose.check.mjs <afos-base> <columns|mosaic> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", shot = ""] = process.argv.slice(2);
const GRACE = 6000;
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-autoclose-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
let gone = new Set(), sid = {};   // the projects whose session and jobs have ended now; a session's identity after a restart
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
await page.route("**/api/fleet-state", async (r) => {
  let j;
  try { j = await (await r.fetch()).json(); } catch { try { await r.abort(); } catch {} return; }
  for (const p of gone) { delete j.sessions[p]; if (j.background[p]) j.background[p].jobs = []; }
  for (const [p, s] of Object.entries(sid)) if (j.sessions[p]) j.sessions[p].sid = s;
  try { await r.fulfill({ json: j }); } catch {}
});
const api = async (path) => (await fetch(base + path)).json();
const poll = async () => { await page.evaluate(() => loadFS()); await page.waitForTimeout(150); };
const tab = (p) => `.area.chat .tabs .tab[data-tab='${p}']`;
const tabsNow = async () => {
  const st = await page.evaluate(() => ({
    tabs: [...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].map((t) => t.dataset.tab),
    auto: [...document.querySelectorAll(".area.chat .tabs .tab[data-auto]")].map((t) => t.dataset.tab),
    activeTab, grace: AutoTabs.GRACE_MS,
  }));
  const d = (await api("/api/state")).desktops;
  return { ...st, handTabs: d.tabs, closed: d.closed, savedActive: d.active_tab };
};
await fetch(base + "/api/mosaic", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ mode: layout }) });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(tab("life"), { timeout: 30000 });   // the automatic tabs come with the first fleet-state poll
await page.waitForSelector(tab("lab"), { timeout: 15000 });
out.layout = await page.evaluate(() => S.layout.mode);
out.defaultGrace = await page.evaluate(() => AutoTabs.GRACE_MS);
await page.evaluate((g) => { AutoTabs.GRACE_MS = g; }, GRACE);
// life, pilot and secret opened by hand (a click on each tab adopts it, CFG-1333); a half-typed line in secret's box; back to the Coordinator
for (const p of ["life", "pilot", "secret"]) {
  await page.click(`${tab(p)} .tname`);
  await page.waitForFunction((x) => activeTab === x, p, { timeout: 10000 });
}
await page.fill("#chat-in", "half a thought");
await page.click(`${tab("cfg-agent-fleet")} .tname`);
await page.waitForFunction(() => activeTab === S.coordinator, null, { timeout: 10000 });
await poll();
out.start = await tabsNow();
out.start.draft = await page.evaluate(() => drafts.secret);
// pilot restarts: its session and job gone for a moment (cls → /exit → af), then back with a new session id
gone = new Set(["pilot"]);
await poll();
out.restartGone = await tabsNow();
await page.waitForTimeout(2000);
await poll();
out.restartStill = await tabsNow();
gone = new Set(); sid = { pilot: "21:s-21b" };
await poll();
out.restartBack = await tabsNow();
// life ends (`end`), secret ends (its box holds the draft), lab's job ends (its tab came by itself); pilot goes on
gone = new Set(["life", "secret", "lab"]);
await poll();
out.endedNow = await tabsNow();
await page.waitForTimeout(GRACE + 1000);
await poll();
await page.waitForFunction(() => !document.querySelector(".area.chat .tabs .tab[data-tab='life']"), null, { timeout: 10000 });
out.afterGrace = await tabsNow();
if (shot) await page.screenshot({ path: shot });
// the draft cleared: secret goes at the next look (he opens it, empties the box, leaves it)
await page.click(`${tab("secret")} .tname`);
await page.waitForFunction(() => activeTab === "secret", null, { timeout: 10000 });
await poll();
out.secretOpen = await tabsNow();
await page.fill("#chat-in", "");
await page.click(`${tab("cfg-agent-fleet")} .tname`);
await page.waitForFunction(() => activeTab === S.coordinator, null, { timeout: 10000 });
await poll();
out.draftGone = await tabsNow();
// he is on pilot's tab when it ends: it stays while he is there, goes once he leaves
await page.click(`${tab("pilot")} .tname`);
await page.waitForFunction(() => activeTab === "pilot", null, { timeout: 10000 });
gone = new Set(["life", "secret", "lab", "pilot"]);
await poll();
await page.waitForTimeout(GRACE + 1000);
await poll();
out.activeKept = await tabsNow();
await page.click(`${tab("cfg-agent-fleet")} .tname`);
await page.waitForFunction(() => activeTab === S.coordinator, null, { timeout: 10000 });
await poll();
out.activeLeft = await tabsNow();
// a reload: what closed stays closed (it was taken out of the desktop's tabs), nothing comes back by itself
await page.reload({ waitUntil: "domcontentloaded" });
await page.waitForSelector(tab("cfg-agent-fleet"), { timeout: 30000 });
await page.waitForTimeout(800);
await poll();
out.reloaded = await tabsNow();
console.log(JSON.stringify(out));
await ctx.close();
