// CFG-1392 in a real headless Chrome against tests/test_quietpoll_chrome.py's fixture desk (tests/perf_idle.py: eight live
// sessions, background agents and jobs, a question, the calendar, small generated GIFs). The page's clock is Playwright's
// (timers run only when this script advances them), so nothing but the call measured touches the page. Measures:
//  - quiet polls: every periodic poll and redraw, called twice with nothing changed on the server, and the DOM nodes each one
//    touched (a MutationObserver over the whole document) — each should touch none;
//  - a change is still drawn: one session's context moves, the next fleet-state poll redraws that tab's marks and nothing else;
//  - the look: the taskbar's backdrop-filter; the chat's tab buttons' images (the static icon, the DEV: "the tab buttons on
//    the chat dont need … animated gifs") while the tiles keep the GIFs; no background-work count on a tab button while the
//    open tab's strip lists the agents and jobs (the DEV: "the background jobs with their spinners dont need to be shown in
//    the tab button at all");
//  - hidden (the DEV: "is there a way to save on compute while afos window is minimized or tab in background"): 65 s of the
//    page's timers while it is hidden — the fetches and DOM mutations they cause — then shown: what it fetches;
//  - the docked browser while hidden: its window is hidden once, nothing more, and shown again once.
// Prints one JSON line. Usage: node tests/quietpoll.check.mjs <afos-base> <list.txt of the stub> <chat|console>
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const [base, listFile, view = "chat"] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const browser = await chromium.launch({ executablePath: exe, headless: true, chromiumSandbox: true });
const ctx = await browser.newContext({ viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const reqs = [];
page.on("request", (r) => { const u = new URL(r.url()); if (u.pathname.startsWith("/api/")) reqs.push({ path: u.pathname, method: r.method(), body: r.postData() }); });

// the docked browser's mirror, faked once the script says so (the extension is not here); show / hide answered as a paired
// browser would
let fakeDock = null;
await page.route("**/api/dock", async (route) => {
  if (route.request().method() !== "GET") return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ ok: true }) });
  const r = await route.fetch(), s = await r.json();
  return route.fulfill({ response: r, body: JSON.stringify(fakeDock ? { ...s, ...fakeDock } : s) });
});
let cdFake = false;   // the fleet state with alpha in the automatic cls's countdown (the countdown phase below)
await page.route("**/api/fleet-state", async (route) => {
  if (!cdFake) return route.continue();
  const r = await route.fetch(), s = await r.json();
  s.autocls = { ...(s.autocls || {}), on: true };
  s.sessions.alpha = { ...s.sessions.alpha, autocls: { state: "countdown", ends_in: 9, pct: 81, reason: null, postponed: 0 } };
  return route.fulfill({ response: r, body: JSON.stringify(s) });
});
await page.route("**/api/state*", async (route) => {
  if (route.request().method() !== "GET" || !fakeDock) return route.continue();
  const r = await route.fetch(), s = await r.json();
  return route.fulfill({ response: r, body: JSON.stringify({ ...s, dock: { ...(s.dock || {}), ...fakeDock } }) });
});

await page.addInitScript((consoleView) => {
  try { localStorage.setItem("aos.nextTab", "next"); localStorage.setItem("aos.expert", consoleView ? "1" : ""); } catch { /* about:blank */ }
  let hidden = false;   // headless Chrome reports every tab visible: the page's visibility, switchable from the script
  Object.defineProperty(Document.prototype, "hidden", { configurable: true, get: () => hidden });
  Object.defineProperty(Document.prototype, "visibilityState", { configurable: true, get: () => (hidden ? "hidden" : "visible") });
  window.__aosHide = (h) => { hidden = h; document.dispatchEvent(new Event("visibilitychange")); };
  window.__mut = [];
  const what = (n) => { const e = n.nodeType === 1 ? n : n.parentElement; if (!e) return "?";
    const own = `${e.tagName.toLowerCase()}${e.id ? "#" + e.id : ""}${typeof e.className === "string" && e.className ? "." + e.className.trim().split(/\s+/).join(".") : ""}`;
    const up = e.parentElement?.closest?.("[id], .tab[data-tab], .area[data-w], .persona[data-id]");
    return (up ? (up.id ? "#" + up.id : up.dataset.tab ? `tab:${up.dataset.tab}` : up.dataset.w ? `area:${up.dataset.w}` : up.dataset.id) + " > " : "") + own; };
  window.__watch = () => {
    window.__mut = [];
    new MutationObserver((recs) => { for (const r of recs) window.__mut.push(`${r.type}${r.attributeName ? "[" + r.attributeName + "]" : ""} ${what(r.target)}`); })
      .observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
  };
}, view === "console");
const T0 = Date.now();
await page.clock.install({ time: T0 });
await page.clock.pauseAt(T0 + 1000);   // the page's time moves only when this script says (runFor), never by itself
await page.addInitScript(() => {   // every timer callback counted (after the clock's own: these wrap its fake timers)
  window.__fired = 0;
  for (const k of ["setTimeout", "setInterval"]) {
    const real = window[k];
    window[k] = (fn, ms, ...a) => real(typeof fn === "function" ? (...x) => { window.__fired++; return fn(...x); } : fn, ms, ...a);
  }
});
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
const step = async (ms, n = 1, real = 120) => { for (let i = 0; i < n; i++) { await page.clock.runFor(ms); await page.waitForTimeout(real); } };
for (let i = 0; i < 80 && !(await page.$(".area.chat .tabs .tab[data-tab='lab'] .tst")); i++) await step(500);
await step(1000, 14, 250);   // the first polls and their redraws (the apps, the calendar, the fleet state, the transcript)
// the quiet rounds start early in a minute of the page's clock and last ~6 s of it: no minute passes during them (the clock
// and the calendar's 'now' line move once a minute, rightly)
const sec = (await page.evaluate(() => Date.now())) % 60000;
if (sec > 20000) await step(60000 - sec + 2000, 1, 400);
await page.evaluate(() => clock());   // the taskbar's clock shows this minute (its 15-s tick may still show the last one)
await page.evaluate(() => window.__watch());
const mutations = async (expr) => {   // the DOM nodes one call touched
  await page.evaluate(() => { window.__mut.length = 0; });
  await page.evaluate(`(async () => { await (${expr}); })()`);
  await step(50, 3, 150);   // its follow-ups (a frame, a microtask) included
  return page.evaluate(() => window.__mut.splice(0));
};

// ---- quiet polls: nothing changed on the server, so none should touch a node ----
const POLLS = { loadFS: "loadFS()", refreshTab: "refreshTab()", "load(true)": "load(true)", loadApps: "loadApps()", loadServices: "loadServices()",
  loadCal: "loadCal()", msgsLoad: "msgsLoad()", clock: "clock()", pollPersona: "pollPersona()", dockTabsLoad: "dockTabsLoad()",
  calNowApply: "calNowApply()", bgTick: "bgTick()", acTick: "acTick()", msgTimes: "msgTimes()", renderNight: "renderNight()", renderBadge: "renderBadge()",
  renderGlance: "renderGlance()" };
// a hover text that tells the time ("last active 7 s ago", a background agent's row) and a running row's runtime ("running
// for 11 min", its minute turning) change with the clock: written where they stand — counted apart (clock), every other
// mutation is a redraw (quiet)
const quiet = {}, titles = {};
const byClock = (x) => x.startsWith("attributes[title]") || ((x.startsWith("characterData") || x.startsWith("childList")) && x.endsWith("span.bg-time"));
for (const round of [1, 2]) for (const [k, expr] of Object.entries(POLLS)) {
  const all = await mutations(expr), m = all.filter((x) => !byClock(x));
  if (m.length) quiet[`${k}#${round}`] = [m.length, ...[...new Set(m)].slice(0, 6)];
  if (all.length > m.length) titles[`${k}#${round}`] = [...new Set(all.filter(byClock))].slice(0, 4);
}

// ---- the timers of an idle minute (the DEV: '"250 ms auto-cls tick" WHAT? … and the calendar every second???'): the periods
// running, and how many callbacks one minute fires with nothing on screen changing ----
const periods = await page.evaluate(() => Quiet.active());
await page.evaluate(() => { window.__fired = 0; });
await step(1000, 60, 20);
await page.waitForTimeout(500);
const idleMinute = { periods, fired: await page.evaluate(() => window.__fired), calTimer: await page.evaluate(() => !!calNowTimer) };

// ---- the automatic cls's countdown: its 1-s tick runs while one is shown, and only then (the server's fleet state says
// alpha counts down: 9 s left, the switch on) ----
const before1s = await page.evaluate(() => Quiet.active().filter((ms) => ms <= 1000));
cdFake = true;
const countdown = await page.evaluate(async () => {
  await loadFS();
  return { during: Quiet.active().filter((ms) => ms <= 1000),
    text: document.querySelector(".area.chat .tabs .tab[data-tab='alpha'] .tcls[data-kind='countdown']")?.textContent || null };
});
countdown.before = before1s;
await step(1000, 2, 100);
countdown.after2s = await page.evaluate(() => document.querySelector(".area.chat .tabs .tab[data-tab='alpha'] .tcls[data-kind='countdown']")?.textContent || null);
cdFake = false;
countdown.ended = await page.evaluate(async () => { await loadFS(); return Quiet.active().filter((ms) => ms <= 1000); });

// ---- a change is drawn: alpha's context 27 % → 61 %; the fleet state's next poll redraws alpha's tab marks only ----
const before = await page.evaluate(() => document.querySelector(".area.chat .tabs .tab[data-tab='alpha'] .tring")?.title || null);
writeFileSync(listFile, readFileSync(listFile, "utf8").replace(/^(alpha: .*context )\d+ %/m, "$161 %"));
let changed = null;
for (let i = 0; i < 30 && !changed; i++) {   // the server keeps its session list 10 s
  const m = await mutations("loadFS()");
  const ring = await page.evaluate(() => document.querySelector(".area.chat .tabs .tab[data-tab='alpha'] .tring")?.title || null);
  if (ring !== before) changed = { ring, touched: [...new Set(m.filter((x) => !byClock(x)))] };
  else await page.waitForTimeout(500);
}

// ---- the look ----
const look = await page.evaluate(() => ({
  taskbarBackdrop: getComputedStyle(document.querySelector("#taskbar")).backdropFilter,
  taskbarBg: getComputedStyle(document.querySelector("#taskbar")).backgroundColor,
  tabImgs: [...document.querySelectorAll(".area.chat .tabs .tab[data-tab] img")].map((i) => i.getAttribute("src")),
  tileGifs: [...document.querySelectorAll(".area.projects .tile img")].map((i) => i.getAttribute("src")).filter((s) => s.startsWith("/api/agif/")).length,
  tabBg: document.querySelectorAll(".area.chat .tabs .tbg").length,
  stripRows: [...document.querySelectorAll(".area.chat .bgwork .bg-row")].map((r) => r.className),
  coordTab: activeTab,
}));

// ---- the DEV's pick "Animate only while busy": a tile's GIF moves while its session works, its first frame stands still
// otherwise; alpha stops working → its tile's picture changes once, and stays ----
const tilePics = () => page.evaluate(() => Object.fromEntries([...document.querySelectorAll(".area.projects .tile[data-id]")]
  .map((t) => [t.dataset.id.replace(/^project:/, ""), t.querySelector(":scope > img")?.getAttribute("src") || ""])
  .filter(([, s]) => s.startsWith("/api/agif/"))));
const animate = { before: await tilePics() };
writeFileSync(listFile, readFileSync(listFile, "utf8").replace(/^alpha: busy,/m, "alpha: idle,"));
let swapped = null;
for (let i = 0; i < 30 && !swapped; i++) {
  const m = await mutations("loadFS()");
  const src = (await tilePics()).alpha;
  if (src && src.endsWith(".png")) swapped = { src, touched: m.filter((x) => x.includes("img")) };
  else await page.waitForTimeout(300);
}
animate.swapped = swapped;
animate.after = [];
for (let i = 0; i < 3; i++) animate.after.push(...(await mutations("loadFS()")).filter((x) => x.includes("img")));
animate.still = await page.evaluate(() => { const i = document.querySelector(".area.projects .tile[data-id='project:alpha'] > img");
  return i ? { complete: i.complete, w: i.naturalWidth } : null; });

// ---- the DEV: "The Start button animates only on mouse over, otherwise it shows the first frame. <the coordinator's> face
// blinks only while he has a session open, or on mouse over." — any persona whose face is an animated GIF; here the
// Companion's (the fixture's map), her session: her own chat, open as a tab ----
const faces = {};
const startSrc = () => page.evaluate(() => document.querySelector("#tb-start img.start-gif")?.getAttribute("src") || null);
const localSrc = () => page.evaluate(() => document.querySelector(".area.chat .team-strip .persona[data-id='persona:companion'] img")?.getAttribute("src") || null);
const away = () => page.mouse.move(5, 400);
faces.start = await startSrc();
await page.mouse.move(1280, 1299);   // CFG-1714: the auto-hidden taskbar comes in at the bottom edge first
await step(400, 1, 100); await step(300, 1, 300);   // the page's paused clock: its 300 ms, then the slide
if (!(await page.evaluate(() => document.documentElement.classList.contains("tb-shown")))) throw new Error("the taskbar did not come in");
await page.hover("#tb-start"); await step(50, 2, 100);
faces.startHover = await startSrc();
await away(); await step(50, 2, 100);
faces.startLeft = await startSrc();
faces.local = await localSrc();
await page.hover(".area.chat .team-strip .persona[data-id='persona:companion'] img"); await step(50, 2, 100);
faces.localHover = await localSrc();
await away(); await step(50, 2, 100);
faces.localLeft = await localSrc();
await page.evaluate(() => openTab("persona:companion")); await step(250, 4, 150);
faces.localOpen = await localSrc();
await page.evaluate(() => closeTab("persona:companion")); await step(250, 4, 150);
faces.localClosed = await localSrc();
faces.active = await page.evaluate(() => activeTab);

// ---- hidden: a minute of the page's timers, minimized ----
const hiddenReqs = [], hiddenMut = [];
reqs.length = 0;
await page.evaluate(() => { window.__mut.length = 0; window.__aosHide(true); });
await step(50, 2, 150);
const atHide = reqs.splice(0).map((r) => `${r.method} ${r.path}`);
await page.evaluate(() => { window.__mut.length = 0; window.__fired = 0; });
await step(1000, 65, 30);
await page.waitForTimeout(800);
const hiddenFired = await page.evaluate(() => window.__fired);   // timer callbacks in the hidden minute: the timers are stopped
hiddenReqs.push(...reqs.splice(0).map((r) => `${r.method} ${r.path}`));
hiddenMut.push(...(await page.evaluate(() => window.__mut.splice(0))));
await page.evaluate(() => window.__aosHide(false));
await step(50, 4, 300);
await page.waitForTimeout(1500);
const shown = {};
for (const r of reqs.splice(0)) if (r.method === "GET") shown[r.path] = (shown[r.path] || 0) + 1;

// ---- the docked browser: hidden once, nothing more while hidden, shown once ----
fakeDock = { window: true, paired: true, tabs: [{ id: 1, url: "https://example.com/", title: "Example", active: true }] };
await page.evaluate(() => load());
await step(500, 6, 200);
await page.evaluate(() => openTab(Dock.TAB));
await step(250, 8, 100);
reqs.length = 0;
await page.evaluate(() => window.__aosHide(true));
await step(1000, 20, 30);
await page.waitForTimeout(500);
const hid = reqs.splice(0), isDockPost = (r) => r.method === "POST" && r.path === "/api/dock";
const dockHidden = hid.filter(isDockPost).map((r) => JSON.parse(r.body).op);
const dockHiddenOther = hid.filter((r) => !isDockPost(r)).map((r) => `${r.method} ${r.path}`);
await page.evaluate(() => window.__aosHide(false));
await step(250, 8, 100);
await page.waitForTimeout(500);
const dockShown = reqs.splice(0).filter((r) => r.method === "POST" && r.path === "/api/dock").map((r) => JSON.parse(r.body).op);

// ---- closing (or reloading) the page: one beacon, POST /api/afos-alive {"gone": true} (CFG-1395) — the page's pagehide,
// its sendBeacon calls recorded as they are made (a beacon of a page going away is not reported to its request events) ----
const beacons = await page.evaluate(() => {
  const sent = [], real = navigator.sendBeacon.bind(navigator);
  navigator.sendBeacon = (url, body) => { sent.push([new URL(url, location.href).pathname, String(body)]); return real(url, body); };
  window.dispatchEvent(new PageTransitionEvent("pagehide", { persisted: false }));
  return sent.filter(([p]) => p === "/api/afos-alive").map(([, b]) => b);
});

console.log(JSON.stringify({ errors, view, quiet, titles, idleMinute, countdown, before, changed, look, animate, faces, atHide, hiddenReqs, hiddenFired, beacons, hiddenMut: [hiddenMut.length, ...[...new Set(hiddenMut)].slice(0, 8)],
  shown, dockHidden, dockHiddenOther, dockShown }));
await browser.close();
