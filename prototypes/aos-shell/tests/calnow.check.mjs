// CFG-1374 in a real headless Chrome with a fake clock (tests/test_calnow_chrome.py): the week's line at the current time in
// today's column, the month's square and line for today, the next meeting lit 30 min ahead until its planned end, blinking
// 3 min either side of its start, and the blinking stopped by a join AFOS can see (a call link clicked in AFOS; a call tab in
// the docked browser, its mirror faked by routing /api/dock and /api/state). Playwright's clock: the page's time runs on its
// own and at() jumps it to a minute before the moment, then runs the page's timers through that minute — so the markers move
// by the page's own timer for each next whole minute (CFG-1392: no 1-s tick any more), as they would in a real minute.
// Prints one JSON line; screenshots <prefix>-week.png (the review lit), <prefix>-week-blink.png, <prefix>-month.png.
// Usage: node tests/calnow.check.mjs <afos-base> [columns|mosaic] [screenshot-prefix]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", prefix = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-calnow-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1400 }, timezoneId: "Europe/Vienna" });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
await post("/api/mosaic", { mode: layout });

// the docked browser's mirror (the extension is not here): a docked window with a site from the start — a call tab can only
// open in a window that is there, and while one is the page looks at its tabs every 2 s (CFG-1392, dock-ui.js dockWatch)
const SITE = { id: 40, url: "https://example.com/", title: "Example", active: true };
let fakeDock = { tabs: [SITE], window: true, paired: true, insets: null };
await page.route("**/api/dock", async (route) => {
  if (route.request().method() !== "GET" || !fakeDock) return route.continue();
  const r = await route.fetch(), s = await r.json();
  return route.fulfill({ response: r, body: JSON.stringify({ ...s, ...fakeDock }) });
});
await page.route("**/api/state*", async (route) => {
  if (route.request().method() !== "GET" || !fakeDock) return route.continue();
  const r = await route.fetch(), s = await r.json();
  return route.fulfill({ response: r, body: JSON.stringify({ ...s, dock: { ...(s.dock || {}), ...fakeDock } }) });
});

// a minute before the moment, then that minute run through: the page's minute timer fires at the moment itself
const at = async (iso) => { const t = new Date(iso).getTime(); await page.clock.setSystemTime(new Date(t - 61000)); await page.clock.runFor(61100); };
const wait = (ms) => page.waitForTimeout(ms);
const T = (hm, day = "09") => `2026-12-${day}T${hm}:00+01:00`;
await page.clock.install({ time: new Date(T("09:20")) });
await page.addInitScript(() => { try { localStorage.setItem("aos.nextTab", "next"); } catch { /* about:blank has none */ } });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await page.waitForSelector(".wkcols .wkcol", { timeout: 30000 });
await wait(1300);

const week = () => page.evaluate(() => {
  const cols = document.querySelector(".wkcols"), all = [...cols.querySelectorAll(":scope > .wkcol")];
  const ttl = (e) => e.textContent.replace(/^\d{2}:\d{2}\s*/, "").trim();
  const today = all.find((c) => c.classList.contains("today")), line = today?.querySelector(".wkbody > .cn-line"), body = today?.querySelector(".wkbody");
  const st = (e) => { if (!e) return null; const s = getComputedStyle(e); return { outline: s.outlineStyle + " " + s.outlineColor, bg: s.backgroundColor }; };
  const lit = [...cols.querySelectorAll(".wkev.cn-lit")], review = [...cols.querySelectorAll(".wkev")].find((e) => /Project review/.test(e.textContent));
  const blinking = cols.querySelector(".wkev.cn-blink"), a = blinking ? getComputedStyle(blinking) : null;
  return { dates: all.map((c) => c.dataset.date), todayCols: all.filter((c) => c.classList.contains("today")).map((c) => c.dataset.date),
    lines: all.filter((c) => c.querySelector(".wkbody > .cn-line")).map((c) => c.dataset.date),
    h0: +cols.dataset.h0, h1: +cols.dataset.h1, hours: cols.style.getPropertyValue("--hours"),
    top: line ? parseFloat(line.style.top) : null, bodyH: body ? body.getBoundingClientRect().height : null,
    linePx: line && body ? line.getBoundingClientRect().top + line.getBoundingClientRect().height / 2 - body.getBoundingClientRect().top : null,
    lit: lit.map(ttl), blink: [...cols.querySelectorAll(".wkev.cn-blink")].map(ttl), joined: [...cols.querySelectorAll(".wkev.cn-joined")].map(ttl),
    litStyle: st(lit[0]), reviewStyle: st(review), anim: a ? { name: a.animationName, dur: a.animationDuration } : null };
});
const shot = async (name) => {
  if (!prefix) return;
  const p = `${prefix}-${name}.png`, area = await page.$(".area.next");
  await (area || page).screenshot({ path: p });
  out.shots.push(p);
};
const out = { errors, layout, shots: [] };

// 1. the line and the clock; 30 min ahead; 3 min ahead
out.w0920 = await week();
await at(T("09:30")); await wait(1300);
out.w0930 = await week();
await at(T("09:40")); await wait(1300);
await shot("week");
await at(T("09:57")); await wait(1300);
out.w0957 = await week();
await shot("week-blink");

// 2. he clicks the call link in AFOS (here: a link in the chat's log; the page's own handler keeps it from navigating)
await page.evaluate(() => {
  const a = document.createElement("a");
  a.id = "cn-call"; a.href = "https://teams.microsoft.com/l/meetup-join/19%3ameeting_review%40thread.v2/0"; a.textContent = "Join the review";
  a.addEventListener("click", (e) => e.preventDefault());
  (document.querySelector(".area.chat .log") || document.querySelector(".area.chat") || document.body).append(a);
});
const t0 = Date.now();
await page.click("#cn-call");
await page.waitForFunction(() => !document.querySelector(".wkev.cn-blink"), null, { timeout: 5000 }).catch(() => {});
out.joinedLink = { ...(await week()), ms: Date.now() - t0 };

// 3. overlapping meetings: the review runs on, the design chat lights up 30 min ahead and blinks 3 min ahead
await at(T("10:00")); await wait(1300);
out.w1000 = await week();
await at(T("10:27")); await wait(1300);
out.w1027 = await week();
// 4. the design chat's call opens as a tab in the docked browser
fakeDock = { tabs: [{ ...SITE, active: false }, { id: 41, url: "https://meet.google.com/abc-defg-hij", title: "Meet - Design chat", active: true }], window: true, paired: true, insets: null };
await page.waitForFunction(() => !document.querySelector(".wkev.cn-blink"), null, { timeout: 8000 }).catch(() => {});
out.joinedTab = await week();
fakeDock = { tabs: [SITE], window: true, paired: true, insets: null };
await at(T("11:00")); await wait(1300);
out.w1100 = await week();

// 5. the month: today's square and the line in it
const month = () => page.evaluate(() => {
  const cells = [...document.querySelectorAll(".mgrid > .mcell[data-date]")];
  const today = cells.filter((c) => c.classList.contains("today")), line = today[0]?.querySelector(":scope > .cn-line");
  const cr = today[0]?.getBoundingClientRect(), lr = line?.getBoundingClientRect();
  const xs = new Set(cells.map((c) => Math.round(c.getBoundingClientRect().left))), ys = new Set(cells.map((c) => Math.round(c.getBoundingClientRect().top)));
  return { today: today.map((c) => c.dataset.date), past: cells.filter((c) => c.classList.contains("past")).map((c) => c.dataset.date),
    lines: cells.filter((c) => c.querySelector(":scope > .cn-line")).map((c) => c.dataset.date),
    top: line ? parseFloat(line.style.top) : null, outline: today[0] ? parseFloat(getComputedStyle(today[0]).outlineWidth) : 0,
    lineInside: !!(cr && lr && lr.top >= cr.top - 1 && lr.bottom <= cr.bottom + 1 && lr.left >= cr.left - 1 && lr.right <= cr.right + 1 && lr.height >= 1),
    cellsPlaced: xs.size === 7 && ys.size >= 5 };
});
await at(T("10:30")); await wait(300);
await page.click(".nseg button:nth-child(2)");   // Month
await page.waitForSelector(".mgrid .mcell[data-date]", { timeout: 15000 });
await wait(1300);
out.m1030 = await month();
await shot("month");
await at(T("15:00")); await wait(1300);
out.m1500 = await month();

// 6. midnight: the month's square moves on its own; the week (back on Next) starts with the new day, redrawn by the tick
await at(T("00:05", "10")); await wait(1300);
const mm = await month();
await page.click(".nseg button:nth-child(1)");   // Next
await page.waitForSelector(".wkcols .wkcol", { timeout: 15000 });
await at(T("00:05", "11")); await wait(2300);   // the next midnight, with the week on the page: the tick redraws it
const wk = await week();
out.midnight = { monthToday: mm.today, monthPast: mm.past, weekFirst: wk.dates[0], weekLines: wk.lines, weekH0: wk.h0 };
console.log(JSON.stringify(out));
await ctx.close();
