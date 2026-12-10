// CFG-1401 part 2, the live fault of 2026-12-10 (afos-hands 0.10): the DEV clicked "+" › Website, a Chrome window opened, was placed
// on the slot and owned — and the server's GET /api/dock stayed {"tabs": [], "windows": [], "current": <that window>}: no website
// button, and the page hid the window at once. After his extension reload at 09:22 the hands log read unpaired → paired →
// pairing refused. Here the REAL extension in a real Chromium, a throwaway AFOS server (the pytest side, tests/test_dock_chrome.py),
// and the server's own mirror as the oracle: after each of these, "+" › Website must give a window the server's /api/dock lists
// (its window in `windows`, its tab in `tabs`):
//   fresh   — the extension as installed and paired
//   restart — its service worker stopped by Chrome (an idle worker is stopped after ~30 s) while a window is docked, and started
//             again by a browser event: the docked window is still in the mirror
//   reload  — his Reload on chrome://extensions with docked windows open: they stay in the mirror, and a new one comes in
// Env: AOS_DOCK_BASE, AOS_DOCK_PAIRING; AOS_DOCK_EXT: another copy of the extension. Prints one JSON line; exit 0.
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const ext = process.env.AOS_DOCK_EXT || join(here, "..", "extension", "afos-hands");
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const { AOS_DOCK_BASE: base, AOS_DOCK_PAIRING: pairing } = process.env;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const errors = [], out = {};
const step = async (name, f) => {
  process.stderr.write(`step: ${name}\n`);
  try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 400)}`); }
};
// a worker that is being stopped can leave an evaluate hanging: nothing here waits longer than this
const bounded = (p, ms = 8000) => Promise.race([p, sleep(ms).then(() => { throw new Error(`no answer in ${ms} ms`); })]);
// whatever happens, the measurements so far come out (the caller's timeout would lose them)
setTimeout(() => { console.log(JSON.stringify({ ...out, errors: [...errors, "watchdog: the check ran out of time"] })); process.exit(0); }, 240000).unref();
const until = async (f, ms = 10000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await sleep(100); } };

const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-dock-link-")), {
  executablePath: exe, headless: true, chromiumSandbox: true, viewport: null,
  args: [`--disable-extensions-except=${ext}`, `--load-extension=${ext}`, "--screen-info={0,0 1920x1200}",
    "--window-size=1600,1000", "--window-position=0,0"] });
let sw = ctx.serviceWorkers()[0];
if (!sw) sw = await ctx.waitForEvent("serviceworker", { timeout: 15000 });
const extId = new URL(sw.url()).host;
const port = new URL(base).port;
await sw.evaluate((cfg) => chrome.storage.local.set(cfg), { server: `ws://127.0.0.1:${port}/api/hands`, token: pairing });
const linkState = async () => ((await bounded(sw.evaluate(() => chrome.storage.local.get("state")), 3000).catch(() => ({}))).state || {}).state;
out.paired = await until(async () => (await linkState()) === "connected");
// before a stop, a reload or a reconnect: the state the options page shows is set aside, so "connected" afterwards is the NEW
// link's own word (the old worker's "connected" stays in chrome.storage across a stop) — and the server must say paired too
const setAside = () => bounded(sw.evaluate(() => chrome.storage.local.set({ state: { state: "set aside by the check" } })));
const relinked = (ms = 15000) => until(async () => (await linkState()) === "connected" && (await api()).paired === true, ms);

// the server's mirror, as the page reads it; reduced to what tells: which windows, which tabs, which one is current
const api = async () => {
  const v = await (await fetch(base + "/api/dock")).json();
  return { windows: v.windows.map((w) => ({ id: w.id, tabs: w.tabs.map((t) => t.id) })), tabs: v.tabs.map((t) => t.id), current: v.current, paired: v.paired };
};
const listed = (v, win) => !!v && v.windows.some((w) => w.id === win.id && win.tabs.every((t) => w.tabs.includes(t))) &&
  win.tabs.every((t) => v.tabs.includes(t));
// every docked window as the extension has it: its id, its tabs (the marker page's too, while it is there)
const dockedNow = () => bounded(sw.evaluate(async () => Promise.all([...docks.keys()].map(async (id) =>
  ({ id, tabs: (await chrome.tabs.query({ windowId: id })).filter((t) => t.id !== markTab).map((t) => t.id) })))));
// what the worker's link is: is the socket events go out on (ws) open, and what the options page shows
const worker = () => bounded(sw.evaluate(async () => ({ ws: ws ? ws.readyState : null, state: ((await chrome.storage.local.get("state")).state || {}).state,
  dockWin, docks: [...docks.keys()] }))).catch((e) => ({ error: String(e.message || e).slice(0, 200) }));

const page = (await ctx.pages())[0] || await ctx.newPage();
page.on("pageerror", (e) => errors.push("page: " + String(e.message || e).slice(0, 200)));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs", { timeout: 30000 });

// "+" › Website, as he clicks it: a new docked window on his new-tab page; → the window the worker made, and the server's mirror
// once it lists it (or as it is after 8 s)
async function plusWebsite(name) {
  await page.bringToFront();
  const before = new Set(await bounded(sw.evaluate(() => [...docks.keys()])));
  await page.click(".area.chat .tab-add");
  await page.click("#tabmenu button.dm[data-kind='website']");
  const win = await until(async () => {
    const w = (await dockedNow()).find((x) => !before.has(x.id));
    return w && w.tabs.length ? w : null;
  }, 10000);
  if (!win) { out[name] = { window: null, worker: await worker(), api: await api() }; return null; }
  const v = await until(async () => { const a = await api(); return listed(a, win) ? a : null; }, 8000) || await api();
  // what he sees: the chat's website button of that window (the page looks at the mirror every 2 s), the chat still on the browser
  const button = await until(async () => !!(await page.$(`.area.chat .tabs .site-tab[data-dtab='${win.id}']`)), 6000);
  out[name] = { window: win, listed: listed(v, win), button, active: await page.evaluate(() => activeTab), api: v, worker: await worker() };
  return win;
}

await step("fresh: + Website is in the server's mirror", async () => { await plusWebsite("fresh"); });

// Chrome stops an idle extension worker (~30 s without events); a browser event starts it again — the worker's memory is gone,
// what it kept in chrome.storage is not
await step("restart: the worker stopped and started again while a window is docked", async () => {
  const cdp = await ctx.newCDPSession(page);
  const old = sw;
  await bounded(sw.evaluate(() => { self.__beforeStop = true; }));   // the worker's memory: gone once it was really stopped
  await setAside();
  await cdp.send("ServiceWorker.enable");
  await cdp.send("ServiceWorker.stopAllWorkers");
  out.restart_stopped = await until(async () => !ctx.serviceWorkers().includes(old) || (await bounded(old.evaluate(() => 1), 1500).then(() => false, () => true)), 8000);
  const wake = await ctx.newPage();   // a tab created: the worker's tabs.onCreated starts it
  const mine = (w) => w.url().startsWith(`chrome-extension://${extId}/`);
  out.restart_new_worker = await until(async () => {
    for (const w of ctx.serviceWorkers().filter(mine)) {
      if (await bounded(w.evaluate(() => self.__beforeStop !== true), 1500).catch(() => false)) { sw = w; return true; }
    }
    return false;
  }, 15000);
  await wake.close();
  out.restart_repaired = await relinked();
  const kept = out.fresh && out.fresh.window;
  out.restart_kept = kept ? await until(async () => listed(await api(), kept), 8000) : null;
  out.restart_api = await api();
  await plusWebsite("restart");
});

// his Reload on chrome://extensions (developer mode on, as in his Chrome) with docked windows open
await step("reload: the extension reloaded with docked windows open", async () => {
  const old = sw;
  const extWin = await sw.evaluate(async () => (await chrome.windows.create({ url: "chrome://extensions/", focused: false })).id);
  const ep = await until(async () => ctx.pages().find((p) => p.url().startsWith("chrome://extensions")), 8000);
  await sleep(800);
  await ep.evaluate(async () => { await chrome.developerPrivate.updateProfileConfiguration({ inDeveloperMode: true }); });
  await setAside();
  await ep.evaluate((id) => chrome.developerPrivate.reload(id, { failQuietly: true }), extId);
  sw = await until(async () => ctx.serviceWorkers().find((w) => w !== old && w.url().startsWith(`chrome-extension://${extId}/`)), 15000) || old;
  out.reload_new_worker = sw !== old;
  out.reload_repaired = await relinked();
  await ep.close().catch(() => {});
  await sw.evaluate((id) => chrome.windows.remove(id), extWin).catch(() => {});
  out.reload_worker = await worker();
  const kept = await dockedNow();
  out.reload_kept = await until(async () => { const a = await api(); return kept.length && kept.every((w) => listed(a, w)); }, 8000);
  await plusWebsite("reload");
  // the window closed by him goes from the mirror too — every change of the docked windows reaches the server
  const gone = out.reload && out.reload.window;
  if (gone) {
    await sw.evaluate((id) => chrome.windows.remove(id), gone.id);
    out.reload_closed = await until(async () => { const a = await api(); return !a.windows.some((w) => w.id === gone.id); }, 8000);
  }
});
// what an install, a reload or a browser start does: the worker connects twice at once (Chrome's onInstalled / onStartup beside
// its own start; or the token saved while it connects) — and the first connect's read of the token is answered last, as a busy
// browser may answer it. Made sure here: that read is held back 500 ms (`race_reads` shows the order the reads came back in)
await step("race: two connects at once, the first answered last", async () => {
  await setAside();
  out.race_reads = await bounded(sw.evaluate(async () => {
    const area = chrome.storage.local, get = area.get, reads = [];
    let first = true;
    area.get = function (keys, ...rest) {
      const p = get.call(area, keys, ...rest);
      if (![].concat(keys).includes("token")) return p;
      const slow = first;
      first = false;
      return p.then((v) => new Promise((r) => setTimeout(() => { reads.push(slow ? "slow" : "fast"); r(v); }, slow ? 500 : 0)));
    };
    connect(); connect();
    await new Promise((r) => setTimeout(r, 900));
    area.get = get;
    return reads;
  }), 5000);
  out.race_repaired = await relinked(10000);
  out.race_worker = await worker();
  await plusWebsite("race");
});
out.final_api = await api();
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
