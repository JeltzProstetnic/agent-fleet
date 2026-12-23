// CFG-1697 (the user 2026-12-22/23: "people widget keeps reloading every few seconds to minutes", "every time i change tab in the
// main chat widget the people widget rebuilds slowly and visibly"), measured on the live Z8: the 60-s quiet /api/state poll
// rebuilt the whole desk nearly every minute — the projects' counters (commits60d, last, recent, live state) and the echo of the
// page's own tab switch (desktops.active_tab) moved. In a real headless Chrome on tests/perf_idle.py's fixture desk, the quiet
// load (app.js load(true)) is called after the server's state changed in one way at a time:
//  - only a project's counters  → the Projects widget alone is redrawn; People and every other widget stay the same nodes;
//  - only desktops.active_tab   → nothing is redrawn;
//  - something else (a person)  → the desk is redrawn as before (People a new node).
// Prints one JSON line. Usage: node tests/quietload.check.mjs <afos-base>
import { existsSync, readdirSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const browser = await chromium.launch({ executablePath: exe, headless: true, chromiumSandbox: true });
const page = await (await browser.newContext({ viewport: { width: 2560, height: 1300 } })).newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
let mutate = null;   // what the next GET /api/state changes in the server's answer
await page.route("**/api/state*", async (route) => {
  if (route.request().method() !== "GET" || !mutate) return route.continue();
  const r = await route.fetch(), s = await r.json();
  mutate(s);
  return route.fulfill({ response: r, body: JSON.stringify(s) });
});
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#desk .area.people", { timeout: 30000 });
await page.waitForTimeout(1500);

const mark = () => page.evaluate(() => { [...document.querySelectorAll("#desk .area")].forEach((a, i) => { a.__mark = i + 1; }); });
const rebuilt = () => page.evaluate(() => [...document.querySelectorAll("#desk .area")].filter((a) => !a.__mark)
  .map((a) => [...a.classList].filter((c) => c !== "area").join(".")).sort());
const done = [];   // every round's change stays in the server's later answers: a round measures its own change only
async function round(fn) {
  const fixed = (s) => { for (const f of done) f(s, true); };
  mutate = (s) => { fixed(s); fn(s, false); };
  await mark();
  await page.evaluate(() => load(true));
  await page.waitForTimeout(600);
  done.push(fn);
  mutate = (s) => fixed(s);
  return rebuilt();
}
const out = { errors };
// the first draw saves the desktop's default mosaic layout to the server: the first quiet look sees that once — a warm-up look first
await page.evaluate(() => load(true));
await page.waitForTimeout(600);
const PID = await page.evaluate(() => (S.items.projects.find((x) => !x.live) || S.items.projects[0]).id);   // a tile shows a project's status while no session is live
out.projects = await round((s) => { const p = s.items.projects.find((x) => x.id === PID); p.commits60d = 999; p.last = "just now"; p.status = "just now"; delete p.live; });
out.projectsText = await page.evaluate(() => document.querySelector("#desk .area.projects")?.textContent.includes("just now") ?? null);
out.activeTab = await round((s) => { s.desktops = { ...(s.desktops || {}), active_tab: "elsewhere" }; });
out.person = await round((s) => { const p = (s.items.people || [])[0]; if (p) p.name = "Renamed Person"; });
await browser.close();
console.log(JSON.stringify(out));
