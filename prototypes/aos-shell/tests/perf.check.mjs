// CFG-1392: what AFOS costs at rest, in headless Chrome at the DEV's screen (5120 x 1440 physical at Chrome zoom 80 % = a 6400 x
// 1800 CSS viewport at device scale 0.8) against tests/perf_idle.py's fixture desk. After the page settled it records for N
// seconds, nobody touching it: the CDP Performance metrics' deltas, a trace's paints / raster tasks / layer updates / frames,
// and every DOM mutation with the poll (the request that finished last before it) that caused it. Prints one JSON line.
// With "hidden" the page is hidden (minimized, another tab in front) for the whole recording — emulated in the page, since
// headless Chrome reports every tab visible: document.hidden / visibilityState and the visibilitychange event; a real hidden
// tab also stops drawing, so there only the fetches, the DOM mutations and the script time count — and after it, the fetches
// the page makes in the 3 s after it is shown again.
// Usage: node tests/perf.check.mjs <afos-base> <seconds> [coordinator|dock] [columns|mosaic] [chat|console] [visible|hidden] [trace-out.json]
import { existsSync, readdirSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const [base, secs = "60", tab = "coordinator", layout = "columns", view = "chat", vis = "visible", traceOut = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_HEADLESS_SHELL ||
  join(homedir(), ".cache/ms-playwright/chromium_headless_shell-1200/chrome-headless-shell-linux64/chrome-headless-shell");
const { chromium } = await import(pc);
const browser = await chromium.launch({ executablePath: exe, headless: true, chromiumSandbox: true });
const ctx = await browser.newContext({ viewport: { width: 6400, height: 1800 }, deviceScaleFactor: 0.8 });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
await post("/api/mosaic", { mode: layout });

// the docked browser with three sites: its mirror faked the same in /api/state and /api/dock (the extension is not here), its
// show / hide answered as a paired browser would
const fakeDock = { window: true, paired: true, tabs: [
  { id: 1, url: "https://www.youtube.com/watch?v=x", title: "A video", active: true },
  { id: 2, url: "https://github.com/x/y", title: "y — GitHub", active: false },
  { id: 3, url: "https://news.ycombinator.com/", title: "Hacker News", active: false }] };
await page.route("**/api/dock", async (route) => {
  if (route.request().method() !== "GET") return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ ok: true }) });
  const r = await route.fetch(), s = await r.json();
  return route.fulfill({ response: r, body: JSON.stringify({ ...s, ...fakeDock }) });
});
await page.route("**/api/state*", async (route) => {
  if (route.request().method() !== "GET") return route.continue();
  const r = await route.fetch(), s = await r.json();
  return route.fulfill({ response: r, body: JSON.stringify({ ...s, dock: { ...(s.dock || {}), ...fakeDock } }) });
});

// which request finished when: a mutation is put down to the poll that finished last before it (within 1.5 s), else a timer
const finished = [];
page.on("requestfinished", (r) => { const u = new URL(r.url()); if (u.pathname.startsWith("/api/")) finished.push({ t: Date.now(), path: u.pathname }); });

await page.addInitScript((console_) => { try { localStorage.setItem("aos.nextTab", "next"); localStorage.setItem("aos.expert", console_ ? "1" : ""); } catch { /* about:blank */ } }, view === "console");
await page.addInitScript(() => {   // the page's visibility, switchable from here (window.__aosHide(true|false))
  let hidden = false;
  Object.defineProperty(Document.prototype, "hidden", { configurable: true, get: () => hidden });
  Object.defineProperty(Document.prototype, "visibilityState", { configurable: true, get: () => (hidden ? "hidden" : "visible") });
  window.__aosHide = (h) => { hidden = h; document.dispatchEvent(new Event("visibilitychange")); };
});
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 60000 });
await page.waitForSelector(".area.chat .tabs .tab[data-tab='lab']", { timeout: 60000 });
if (tab === "dock") await page.evaluate(() => openTab(Dock.TAB));
await page.waitForTimeout(9000);   // the first loads (apps, calendar, fleet state, the transcript) and their redraws

const facts = await page.evaluate(() => ({
  gifs: [...document.images].filter((i) => /\.gif(\?|$)/.test(i.src) && i.getClientRects().length).map((i) => ({ src: i.getAttribute("src"), w: i.width, h: i.height, where: i.closest(".tabs") ? "tab" : i.closest("#taskbar") ? "taskbar" : i.closest(".tile, .cloud") ? "tile" : "other" })),
  running: document.getAnimations().filter((a) => a.playState === "running").map((a) => `${a.animationName || a.constructor.name}@${a.effect?.target?.className || a.effect?.target?.tagName || "?"}`.slice(0, 80)),
  taskbarBackdrop: getComputedStyle(document.querySelector("#taskbar")).backdropFilter,
  tabBgBadges: document.querySelectorAll(".area.chat .tabs .tbg").length,
  activeTab,
}));

// the DOM mutations, in the page: each callback's time and what it touched, by region
await page.evaluate(() => {
  const region = (n) => { const e = n.nodeType === 1 ? n : n.parentElement;
    return !e ? "?" : e.closest("#taskbar") ? "taskbar" : e.closest("#bar") ? "bar" : e.closest(".area.chat .tabs") ? "chat-tabs"
      : e.closest("#chat-log") ? "chat-log" : e.closest(".area.chat") ? "chat-other" : e.closest("#desk") ? "desk" : "other:" + (e.id || e.className || e.tagName).toString().slice(0, 30); };
  window.__mut = [];
  new MutationObserver((recs) => {
    const by = {};
    for (const r of recs) { const k = region(r.target); by[k] = (by[k] || 0) + 1; }
    window.__mut.push({ t: performance.timeOrigin + performance.now(), n: recs.length, by });
  }).observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
});

const cdp = await ctx.newCDPSession(page);
await cdp.send("Performance.enable", { timeDomain: "timeTicks" });
const metrics = async () => Object.fromEntries((await cdp.send("Performance.getMetrics")).metrics.map((m) => [m.name, m.value]));
await browser.startTracing(page, { categories: ["devtools.timeline", "disabled-by-default-devtools.timeline.frame", "disabled-by-default-devtools.timeline",
  ...(process.env.AOS_TRACE_CATS ? process.env.AOS_TRACE_CATS.split(",") : [])] });   // e.g. disabled-by-default-devtools.timeline.stack
if (vis === "hidden") { await page.evaluate(() => window.__aosHide(true)); await page.waitForTimeout(300); }
const m0 = await metrics(), t0 = Date.now();
await page.waitForTimeout(Number(secs) * 1000);
const m1 = await metrics(), t1 = Date.now();
const buf = await browser.stopTracing();
if (traceOut) writeFileSync(traceOut, buf);
let shown = null;
if (vis === "hidden") {   // shown again: what it fetches in the next 3 s (one refresh of what is on screen)
  const s0 = Date.now();
  await page.evaluate(() => window.__aosHide(false));
  await page.waitForTimeout(3000);
  shown = {};
  for (const f of finished.filter((r) => r.t >= s0)) shown[f.path] = (shown[f.path] || 0) + 1;
}

const KEYS = ["LayoutCount", "RecalcStyleCount", "LayoutDuration", "RecalcStyleDuration", "ScriptDuration", "TaskDuration", "Nodes", "JSEventListeners"];
const perf = Object.fromEntries(KEYS.map((k) => [k, k.endsWith("Duration") ? +((m1[k] - m0[k]) * 1000).toFixed(1) : m1[k] - m0[k]]));   // durations in ms

const ev = JSON.parse(buf.toString()).traceEvents || [];
const NAMES = ["Paint", "RasterTask", "CompositeLayers", "UpdateLayerTree", "Layerize", "Commit", "PrePaint", "Layout", "UpdateLayoutTree", "ScheduleStyleRecalculation",
  "DrawFrame", "BeginFrame", "BeginMainThreadFrame", "ActivateLayerTree", "Decode Image", "ImageDecodeTask", "Decode LazyPixelRef", "TimerFire", "FireAnimationFrame", "Animation", "PaintImage"];
const trace = {};
for (const n of NAMES) {
  const es = ev.filter((e) => e.name === n && (e.ph === "X" || e.ph === "B" || e.ph === "I" || e.ph === "i" || e.ph === "b" || e.ph === "n" || e.ph === "R"));
  if (es.length) trace[n] = { n: es.length, ms: +(es.reduce((s, e) => s + (e.dur || 0), 0) / 1000).toFixed(1) };
}
// per second of the recording: the main thread's work (script, style, layout, paint) and the raster threads' (raster + image
// decode), in ms — where the periodic spikes are
const tsOf = ev.filter((e) => e.name === "TracingStartedInBrowser" || e.name === "TracingStartedInPage").map((e) => e.ts);
const tStart = tsOf.length ? Math.min(...tsOf) : Math.min(...ev.filter((e) => e.ts > 0).map((e) => e.ts));
const nSec = Math.ceil(Number(secs)) + 1, main = Array(nSec).fill(0), raster = Array(nSec).fill(0);
const MAIN = new Set(["FunctionCall", "TimerFire", "EventDispatch", "UpdateLayoutTree", "Layout", "Paint", "PrePaint", "Layerize", "FireAnimationFrame"]);
for (const e of ev) {
  if (e.ph !== "X" || !e.dur) continue;
  const s = Math.floor((e.ts - tStart) / 1e6);
  if (s < 0 || s >= nSec) continue;
  if (MAIN.has(e.name)) main[s] += e.dur / 1000;
  else if (e.name === "RasterTask" || e.name === "ImageDecodeTask") raster[s] += e.dur / 1000;
}
trace.perSecond = { main: main.map((x) => Math.round(x)), raster: raster.map((x) => Math.round(x)) };

const mut = await page.evaluate(() => window.__mut);
const byPoll = {}, byRegion = {};
let total = 0;
for (const b of mut) {
  const f = [...finished].reverse().find((r) => r.t <= b.t + 20 && b.t - r.t < 1500);
  const k = f ? f.path.replace(/^(\/api\/(?:session|persona-chat|art|agif|icon)\/).*$/, "$1*") : "timer";
  byPoll[k] = (byPoll[k] || 0) + b.n;
  for (const [r, n] of Object.entries(b.by)) byRegion[r] = (byRegion[r] || 0) + n;
  total += b.n;
}
const polls = {};
for (const f of finished.filter((r) => r.t >= t0 && r.t <= t1)) polls[f.path] = (polls[f.path] || 0) + 1;
console.log(JSON.stringify({ errors, secs: (t1 - t0) / 1000, tab, layout, view, vis, facts, perf, trace, mutations: { total, batches: mut.length, byPoll, byRegion }, polls, shown }));
await browser.close();
