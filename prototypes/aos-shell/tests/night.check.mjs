// CFG-1259 (UN-111) + CFG-1269 (UN-118) in a real headless Chrome against a test server whose HOME is a temp dir and whose
// fleet-session.sh and afd are stubs (tests/test_night_chrome.py): the top line's long-running tasks, the account chip (name,
// status symbol, weekly bar), the moon (red under DND since CFG-1383) and its ▾, a session tab's ↻▾ ☾ badge and CRI ring, Settings › Audit log and
// the account panel. Every click goes to the stub; prints one JSON line of what it measured.
// Usage: node tests/night.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-night-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], posts = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
page.on("request", (q) => { const u = new URL(q.url()); if (q.method() === "POST" && /^\/api\/(night|session\/[^/]+\/loop)$/.test(u.pathname)) posts.push({ path: u.pathname, body: JSON.parse(q.postData() || "{}") }); });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#acct .acct-name:not(:empty)", { timeout: 30000 });
await page.waitForFunction(() => document.querySelector("#focus .jbar"), null, { timeout: 15000 }).catch(() => {});
await page.evaluate(() => openTab("alpha"));
await page.waitForSelector(".area.chat .tab[data-tab='alpha'] .tst .tring", { timeout: 15000 });
const color = (sel) => page.$eval(sel, (e) => getComputedStyle(e).color).catch(() => null);
const out = { errors };
// the top bar's Jobs (CFG-1402): its title and one bar per entry; the details are in its dropdown (tests/jobs.check.mjs)
out.top = await page.evaluate(() => ({ focus: document.querySelector("#focus").textContent.trim(), bars: [...document.querySelectorAll("#focus .jbar")].map((b) => b.dataset.state),
  bar: [...document.querySelectorAll("#bar [data-tr]")].map((b) => b.dataset.tr) }));
await page.click("#focus");
await page.waitForSelector("#jobsmenu:not([hidden]) .jm", { timeout: 5000 }).catch(() => {});
out.top.tasks = await page.$$eval("#jobsmenu .jm .tx", (t) => t.map((x) => x.textContent.trim()));
await page.keyboard.press("Escape");
out.acct = await page.evaluate(() => { const a = document.querySelector("#acct"), f = a.querySelector(".acct-week i"), w = a.querySelector(".acct-week");
  return { name: a.querySelector(".acct-name").textContent, status: a.dataset.status, sym: !!a.querySelector(".acct-sym svg"), title: a.title,
    week: Math.round(100 * f.getBoundingClientRect().width / w.getBoundingClientRect().width), weekBand: w.dataset.band, weekH: Math.round(w.getBoundingClientRect().height),
    leftOfMoon: a.getBoundingClientRect().right <= document.querySelector("#bar [data-tr='moon']").getBoundingClientRect().left }; });
out.moon = await page.evaluate(() => { const m = document.querySelector("#bar [data-tr='moon']");
  return { on: m.classList.contains("night-on"), nyi: !!m.dataset.nyi, title: m.title, icon: m.dataset.icon, tone: m.dataset.tone }; });
out.moonColor = await color("#bar [data-tr='moon']");
out.tab = await page.evaluate(() => { const t = document.querySelector(".area.chat .tab[data-tab='alpha']"), q = (s) => t.querySelector(s);
  const ring = q(".tring"), arc = ring?.querySelector(".arc");
  return { loopOn: q(".tloop")?.classList.contains("on"), loopTitle: q(".tloop")?.title, more: q(".tloop-more")?.textContent, care: q(".tcare")?.textContent, careTitle: q(".tcare")?.title,
    badge: q(".tpark")?.textContent, badgeTitle: q(".tpark")?.title, wt: q(".twt")?.textContent, wtTitle: q(".twt")?.title, band: ring?.dataset.band, arc: arc && getComputedStyle(arc).stroke, ringTitle: ring?.getAttribute("title") || ring?.querySelector("title")?.textContent,
    label: [...t.children].find((c) => c.tagName === "SPAN" && !c.classList.contains("dot") && !c.classList.contains("tst"))?.textContent }; });
out.coordTab = await page.evaluate(() => { const t = document.querySelector(".area.chat .tab[data-tab='cfg-agent-fleet']");
  return t ? { ring: t.querySelector(".tring")?.dataset.band, care: !!t.querySelector(".tcare"), loop: !!t.querySelector(".tloop"), wt: !!t.querySelector(".twt") } : null; });
// the moon's ▾: the three switches, care's scope and limit, the parked decisions with their count
await page.click("#bar [data-tr='moon-more']");
await page.waitForSelector("#nightmenu:not([hidden]) .nm-sw", { timeout: 5000 });
out.menu = await page.evaluate(() => { const m = document.querySelector("#nightmenu");
  return { sw: [...m.querySelectorAll(".nm-sw")].map((b) => `${b.dataset.sw}:${b.classList.contains("on") ? "on" : "off"}`),
    scope: [...m.querySelectorAll(".nm-scope input[data-project]")].map((i) => `${i.dataset.project}:${i.checked}`), every: m.querySelector(".nm-every input")?.checked,
    limit: m.querySelector(".nm-limit input")?.value, limitRange: `${m.querySelector(".nm-limit input")?.min}-${m.querySelector(".nm-limit input")?.max}`,
    limitTitle: m.querySelector(".nm-limit")?.title, parkedHd: m.querySelector(".nm-parked-hd")?.textContent, parked: [...m.querySelectorAll(".nm-pk")].map((r) => r.textContent.trim()) }; });
// AFK alone, then care with a scope and a limit (Apply)
await page.click("#nightmenu .nm-sw[data-sw='afk']");
await page.waitForTimeout(400);
await page.evaluate(() => { const m = document.querySelector("#nightmenu"); m.querySelector(".nm-limit input").value = "85"; });
await page.click("#nightmenu .nm-apply");
await page.waitForTimeout(400);
// a parked decision opens its session's tab
await page.click("#bar [data-tr='moon-more']").catch(() => {});
await page.waitForSelector("#nightmenu:not([hidden]) .nm-pk", { timeout: 5000 }).catch(() => {});
await page.evaluate(() => { activeTab = S.coordinator; });
await page.click("#nightmenu .nm-pk[data-project='alpha']").catch(() => {});
await page.waitForTimeout(300);
out.parkedOpens = await page.evaluate(() => activeTab);
// the moon itself: DND is on, so a click is good morning
await page.keyboard.press("Escape");
await page.click("#bar [data-tr='moon']");
await page.waitForTimeout(500);
out.moonToast = await page.$eval("#toast", (t) => (t.hidden ? "" : t.textContent));
// the tab's ↻: looping, so a click ends it; its ▾ picks N restarts
await page.click(".area.chat .tab[data-tab='alpha'] .tloop");
await page.waitForTimeout(400);
await page.click(".area.chat .tab[data-tab='alpha'] .tloop-more");
await page.waitForSelector("#loopmenu:not([hidden]) .lm", { timeout: 5000 });
out.loopMenu = await page.$$eval("#loopmenu .lm", (b) => b.map((x) => x.dataset.mode));
await page.fill("#loopmenu .lm-n", "3");
await page.click("#loopmenu .lm[data-mode='count'] .lm-go");
await page.waitForTimeout(400);
out.loopMenuClosed = await page.$eval("#loopmenu", (m) => m.hidden);
// Settings › Audit log holds the old "Now:" line; the account chip opens the account panel
await page.click("#topnav button[data-p='settings']");
await page.waitForSelector("#infra .audit", { timeout: 5000 });
out.settings = await page.evaluate(() => ({ audit: document.querySelector("#infra .audit")?.textContent.trim(), rows: [...document.querySelectorAll("#infra .set-row button")].map((b) => b.textContent.trim()) }));
await page.click("#acct");
await page.waitForSelector("#infra .account", { timeout: 5000 });
out.account = await page.evaluate(() => ({ lit: document.querySelector("#acct").classList.contains("on"), head: document.querySelector("#infra .account h4")?.textContent,
  under: (() => { const p = document.querySelector("#infra").getBoundingClientRect(), c = document.querySelector("#acct").getBoundingClientRect();
    return p.top >= c.bottom - 1 && p.left <= c.left && p.right >= c.right && innerWidth - p.right < 40; })(),
  fromPx: parseFloat(getComputedStyle(document.querySelector("#infra .account > .w")).fontSize),
  rows: [...document.querySelectorAll("#infra .set-row button")].map((b) => b.textContent.trim()), nyi: [...document.querySelectorAll("#infra [data-nyi]")].map((b) => b.dataset.nyi),
  weeks: [...document.querySelectorAll("#infra .acct-row")].map((r) => r.textContent.trim()) }));
await page.click("#infra .set-row button:has-text('What I know about you')");
await page.waitForSelector("#overlay:not([hidden]) .card h1", { timeout: 5000 }).catch(() => {});
out.insight = await page.$eval("#overlay .card h1", (h) => h.textContent).catch(() => "");
out.posts = posts;
console.log(JSON.stringify(out));
await ctx.close();
