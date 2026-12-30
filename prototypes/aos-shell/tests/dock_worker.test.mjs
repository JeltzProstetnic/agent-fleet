// The docked browser in the afos-hands service worker (CFG-1328 Q-1328-9, fix round 2026-12-07; CFG-1401 part 2): every
// website AFOS opens is a normal Chrome window of its own over the AFOS chat — one AFOS tab each (the DEV Q-1401-WINDOWS "One window
// per AFOS tab"; his words: "the plus website in the top row of the coordinator menu should open a new tab, not merge websites
// into the same chrome pseudo tab. the favorites also. chrome has its own control for sub-tabs") — and its tab strip holds the
// pages that site opened itself. The DEV before: "the browser should keep its adress bar and the favorites bar, as well as the open
// tabs bar if any"; "the plus website should just open a blank chrome page"; "the websites i already closed should not stay in
// the tabs". dock.show places the one AFOS shows from Chrome's own zoom (tabs.getZoom of the AFOS tab) and window bounds
// (windows.get) — the page sends CSS pixels only — and answers with the numbers; the others step aside; every change of their
// tabs goes to AFOS as dock.tabs. CFG-1409: his maximize fills AFOS between its top and bottom bar, the next one puts it back.
// The worker runs in a node vm with a fake `chrome`; tests/dock_ext.check.mjs does it in a real Chromium.
// node --test prototypes/aos-shell/tests/dock_worker.test.mjs (tests/test_dock_worker_js.py runs it inside pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const extDir = join(here, "..", "extension", "afos-hands");
const SOURCE = readFileSync(join(extDir, "background.js"), "utf-8");
const AFOS = "http://127.0.0.1:8431";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const plain = (x) => JSON.parse(JSON.stringify(x));
// The user's AFOS window, maximized on a 5120×1440 screen at 100 %: −8/−8, 5136×1416; 98 DIPs of tab strip, address and bookmarks bar
const AFOS_WIN = { id: 1, type: "normal", state: "maximized", left: -8, top: -8, width: 5136, height: 1416 };
const GEO = { slot: { left: 1700, top: 200, width: 1700, height: 900 }, inner: { width: 5120, height: 1310 }, at: { x: -8, y: -8 } };
const WANT = { left: 1700, top: 290, width: 1700, height: 900 };
// CFG-1409: AFOS's area between its top bar (44 CSS px) and its bottom bar (48): where a pseudo-maximized window goes
const AREA = { left: 0, top: 44, width: 5120, height: 1218 };
const MAXED = { left: 0, top: 134, width: 5120, height: 1218 };
const GEOA = { ...GEO, area: AREA };

// session / local: chrome.storage.session and .local as the worker finds them (an extension reload clears the first, keeps the
// second — measured in Chromium 143); more: windows and tabs that are already there (a browser restart restores them);
// WS: the WebSocket class (afosLink below: the AFOS server's end of a real link); slowToken: ms the FIRST read of the pairing
// token takes longer (two connects at once, the first answered last); ua: the browser's user agent (CFG-1444: Edge's says "Edg/")
const MANIFEST = JSON.parse(readFileSync(join(extDir, "manifest.json"), "utf-8"));
function worker({ session = {}, local = {}, zoom = 1, createMs = 0, tabBase = 500, winBase = 100, more = { wins: [], tabs: [] },
  WS = class {}, slowToken = 0, ua = undefined } = {}) {
  const hooks = {}, sent = [], wins = new Map([[1, { ...AFOS_WIN }]]), tabs = new Map([[11, { id: 11, windowId: 1, url: AFOS + "/", active: true, title: "AFOS 0.2" }]]);
  for (const x of more.wins) wins.set(x.id, { ...x });
  for (const t of more.tabs) tabs.set(t.id, { ...t });
  const store = JSON.parse(JSON.stringify(session)), disk = JSON.parse(JSON.stringify(local));
  const calls = { push: (c) => calls.list.push(plain(c)), list: [] };   // plain copies: the worker's objects are of the vm's realm
  let nextWin = winBase, nextTab = tabBase;
  const listener = (name) => ({ addListener(f) { (hooks[name] ||= []).push(f); }, removeListener() {} });
  const fire = (name, ...a) => (hooks[name] || []).forEach((f) => f(...a));
  let slow = slowToken;
  const area = (o) => ({ get: async (keys) => {
    const v = Object.fromEntries([].concat(keys).filter((k) => k in o).map((k) => [k, JSON.parse(JSON.stringify(o[k]))]));
    if (slow && [].concat(keys).includes("token")) { const ms = slow; slow = 0; await sleep(ms); }
    return v;
  }, set: async (x) => { Object.assign(o, JSON.parse(JSON.stringify(x))); } });
  const populated = (x, q) => ({ ...x, ...(q && q.populate ? { tabs: [...tabs.values()].filter((t) => t.windowId === x.id).map((t) => ({ ...t })) } : {}) });
  // as Chrome does: a window whose bounds or state changed fires onBoundsChanged a moment later (its `state` the OLD one —
  // measured), a minimize only onFocusChanged
  const changed = (id, p) => setTimeout(() => { if (!wins.has(id)) return; if (p.state === "minimized") fire("focus", -1); else fire("bounds", { ...wins.get(id) }); }, 1);
  const newTab = (windowId, url, active = true) => {
    const t = { id: nextTab++, windowId, url: url || "chrome://newtab/", title: url ? "" : "New Tab", active };
    if (active) for (const x of tabs.values()) if (x.windowId === windowId) x.active = false;
    tabs.set(t.id, t); return t;
  };
  const chrome = {
    tabs: { onCreated: listener("created"), onRemoved: listener("removed"), onUpdated: listener("updated"), onActivated: listener("activated"),
      onAttached: listener("attached"), onDetached: listener("detached"),
      query: async (q = {}) => [...tabs.values()].filter((t) => (q.windowId === undefined || t.windowId === q.windowId) && (q.active === undefined || t.active === q.active)).map((t) => ({ ...t })),
      get: async (id) => { if (!tabs.has(id)) throw new Error("No tab"); return { ...tabs.get(id), status: "complete" }; },
      getZoom: async (id) => { calls.push(["getZoom", id]); return zoom; },
      create: async (o) => { calls.push(["tabs.create", o]); const t = newTab(o.windowId, o.url, o.active !== false); fire("created", { ...t }); return { ...t }; },
      update: async (id, p) => { calls.push(["tabs.update", id, p]); const t = tabs.get(id); if (p.active) for (const x of tabs.values()) if (x.windowId === t.windowId) x.active = x.id === id; if (p.url) t.url = p.url; return { ...t }; },
      remove: async (ids) => {
        calls.push(["tabs.remove", ids]);
        for (const id of [].concat(ids)) {
          const t = tabs.get(id); tabs.delete(id);
          const last = ![...tabs.values()].some((x) => x.windowId === t.windowId);   // Chrome closes a window with its last tab
          fire("removed", id, { windowId: t.windowId, isWindowClosing: last });
          if (last && wins.has(t.windowId)) { wins.delete(t.windowId); fire("winRemoved", t.windowId); }
        }
      } },
    windows: {
      onRemoved: listener("winRemoved"), onCreated: listener("winCreated"), onBoundsChanged: listener("bounds"), onFocusChanged: listener("focus"),
      getAll: async (q = {}) => [...wins.values()].filter((x) => !q.windowTypes || q.windowTypes.includes(x.type)).map((x) => populated(x, q)),
      create: async (o) => {
        calls.push(["create", o]);
        await sleep(createMs);
        const w = { id: nextWin++, type: o.type, state: "normal", left: 0, top: 0, width: 1600, height: 1000 };   // created elsewhere, as headless does
        wins.set(w.id, w);
        const t = newTab(w.id, o.url);
        return { ...w, tabs: [{ ...t }] };
      },
      get: async (id, q) => { if (!wins.has(id)) throw new Error(`No window with id: ${id}.`); return populated(wins.get(id), q); },
      update: async (id, p) => { calls.push(["update", id, p]); if (!wins.has(id)) throw new Error("gone"); Object.assign(wins.get(id), p); changed(id, p); return { ...wins.get(id) }; },
      remove: async (id) => { calls.push(["remove", id]); wins.delete(id); for (const [k, t] of tabs) if (t.windowId === id) tabs.delete(k); fire("winRemoved", id); },
    },
    storage: { onChanged: listener("storage"), session: area(store), local: area(disk) },
    runtime: { onStartup: listener("startup"), onInstalled: listener("installed"), onMessage: listener("message"),
      getURL: (p) => "chrome-extension://abcdefghijklmnop/" + p, id: "abcdefghijklmnop", getManifest: () => JSON.parse(JSON.stringify(MANIFEST)) },
    scripting: { executeScript: async () => [] },
    declarativeNetRequest: { getSessionRules: async () => [], updateSessionRules: async () => {} },
    webRequest: { onErrorOccurred: listener("netError") },
  };
  const policy = JSON.parse(readFileSync(join(extDir, "policy.json"), "utf-8"));   // the bundled policy, as fetch(getURL) gives it
  const fetch = async (u) => { if (!String(u).endsWith("/policy.json")) throw new Error("offline"); return { json: async () => policy }; };
  // the worker's own timers (a link's keepalive, its reconnect) never keep node running once a test is done
  const unref = (t) => { if (t && t.unref) t.unref(); return t; };
  const ctx = vm.createContext({ chrome, console, TextEncoder, crypto: globalThis.crypto, setTimeout: (...a) => unref(setTimeout(...a)), clearTimeout,
    setInterval: (...a) => unref(setInterval(...a)), clearInterval, URL, fetch, WebSocket: WS, __sent: (s) => sent.push(JSON.parse(s)),
    ...(ua === undefined ? {} : { navigator: { userAgent: ua } }) });
  ctx.importScripts = (...files) => { for (const f of files) vm.runInContext(readFileSync(join(extDir, f), "utf-8"), ctx); };
  vm.runInContext(SOURCE, ctx);
  // the paired link to AFOS, and the AFOS origins it pushed — set once the worker's own connect() (no token here) has run
  const link = () => vm.runInContext(`if (!ws) { ws = { readyState: 1, send: (s) => __sent(s) }; afosOrigins = [${JSON.stringify(AFOS)}]; }`, ctx);
  const handle = async (m) => { await sleep(5); link(); return plain(await vm.runInContext("handle", ctx)(m)); };
  const box = (id) => { const w = wins.get(id); return w && { left: w.left, top: w.top, width: w.width, height: w.height }; };
  return { handle, calls: calls.list, sent, wins, tabs, store, disk, fire, ctx, box, link,
    opened: (id) => vm.runInContext(`opened.has(${id})`, ctx), dockWin: () => vm.runInContext("dockWin", ctx),
    docked: () => plain(vm.runInContext("[...docks.keys()]", ctx)) };
}
const creates = (w) => w.calls.filter((c) => c[0] === "create");
const mirrors = (w) => w.sent.filter((m) => m.event === "dock.tabs");
const moves = (w) => w.calls.filter((c) => c[0] === "update");
const shape = (m) => m.windows.map((x) => [x.id, x.tabs.map((t) => t.id)]);
// the same browser after its extension was reloaded: what is on screen stays, with its ids; storage.session is gone
function reloaded(w, o = {}) {
  return worker({ local: w.disk, tabBase: 700, winBase: 200, ...o,
    more: { wins: [...w.wins.values()].filter((x) => x.id !== 1), tabs: [...w.tabs.values()].filter((t) => t.id !== 11) } });
}

test("open with no docked window: ONE normal window (tab strip, address and bookmarks bar) placed exactly over the slot", async () => {
  const w = worker();
  const r = await w.handle({ id: 1, cmd: "dock.show", open: "https://www.youtube.com/", ...GEO });
  console.log("open:", JSON.stringify(r));
  assert.equal(r.ok, true); assert.equal(r.created, true); assert.equal(r.tab, 500); assert.equal(r.window, 100);
  assert.equal(creates(w)[0][1].type, "normal");
  assert.equal(creates(w)[0][1].url, "https://www.youtube.com/");
  assert.deepEqual(w.box(100), WANT, "where the slot is on the screen, from Chrome's zoom and the AFOS window's bounds");
  assert.deepEqual(r.geom.target, WANT); assert.deepEqual(r.geom.actual, WANT);   // read back after the update
  assert.deepEqual(r.geom.afos, { left: -8, top: -8, width: 5136, height: 1416 }); assert.equal(r.geom.zoom, 1);
  assert.deepEqual(r.geom.slot, GEO.slot); assert.deepEqual(r.geom.inner, GEO.inner);
  assert.equal(w.opened(500), true, "the hands may act in it: AFOS opened it");
  assert.ok(w.calls.some((c) => c[0] === "getZoom" && c[1] === 11), "the zoom of the AFOS tab itself");
});

// CFG-1401 part 2 (the DEV Q-1401-WINDOWS "One window per AFOS tab")
test("CFG-1401: every website AFOS opens is a window of its own, '+' Website his new-tab page; the one shown before steps aside", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://www.youtube.com/", ...GEO });
  const b = await w.handle({ id: 2, cmd: "dock.show", open: "https://www.youtube.com/watch?v=b", ...GEO });   // a favourite of the same site
  const c = await w.handle({ id: 3, cmd: "dock.show", open: "", ...GEO, minimize: false });
  console.log("three opens:", JSON.stringify([a.window, b.window, c.window]), JSON.stringify(creates(w).map((x) => x[1].url)));
  assert.deepEqual([a.window, b.window, c.window], [100, 101, 102], "three websites, three windows — never merged by site");
  assert.deepEqual([a.created, b.created, c.created], [true, true, true]);
  assert.equal(creates(w)[2][1].url, undefined, "'+' Website: the window opens on his new-tab page");
  assert.equal(w.tabs.get(c.tab).windowId, 102);
  for (const x of [a, b, c]) assert.equal(w.opened(x.tab), true);
  assert.equal(w.wins.get(100).state, "minimized", "no Windows helper: the website shown before is minimized");
  assert.equal(w.wins.get(101).state, "normal", "minimize: false — AFOS's Windows helper hid it (CFG-1389): nothing minimized");
  assert.equal(w.dockWin(), 102); assert.deepEqual(w.docked(), [100, 101, 102]);
  assert.deepEqual(w.box(102), WANT, "the new one over the slot");
  assert.equal(w.calls.filter((x) => x[0] === "tabs.create").length, 0, "no website is a tab in another one's window");
});

test("CFG-1401: a show names the AFOS tab (its window) — that one comes back over the slot, the one shown steps aside", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO });
  const r = await w.handle({ id: 3, cmd: "dock.show", ...GEO, win: a.window });
  console.log("switch:", JSON.stringify(r));
  assert.equal(r.ok, true); assert.equal(r.window, 100); assert.equal(r.created, false);
  assert.equal(w.wins.get(100).state, "normal"); assert.deepEqual(w.box(100), WANT);
  assert.equal(w.wins.get(101).state, "minimized");
  assert.equal(w.dockWin(), 100);
  const same = await w.handle({ id: 4, cmd: "dock.show", ...GEO });   // no window named: the one AFOS shows
  assert.equal(same.window, 100);
  assert.equal((await w.handle({ id: 5, cmd: "dock.show", ...GEO, win: 1 })).ok, false, "never AFOS's own window");
  assert.equal((await w.handle({ id: 6, cmd: "dock.show", ...GEO, win: 999 })).gone, true, "a window he closed: gone, never reopened");
  assert.equal(creates(w).length, 2);
});

test("Chrome's zoom of the AFOS tab is used, never a guess: at 80 % the CSS slot is 0.8 of itself in DIPs", async () => {
  const w = worker({ zoom: 0.8 });
  const geo = { slot: { left: 2125, top: 250, width: 2125, height: 1125 }, inner: { width: 6400, height: 1637.5 }, at: { x: -8, y: -8 } };
  const r = await w.handle({ id: 1, cmd: "dock.show", open: "https://orf.at/", ...geo });
  assert.deepEqual(w.box(100), WANT, JSON.stringify(r.geom));
  assert.equal(r.geom.zoom, 0.8);
});

test("the measured content origin places it; a measurement of another window size is stale — inferred, and said so", async () => {
  const w = worker();
  // the helper measured the page 8 DIPs right of and 106 DIPs below the AFOS window's corner, the window then 5136×1416
  const r = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO, content: { dx: 8, dy: 106, width: 5136, height: 1416 } });
  assert.deepEqual(w.box(100), { left: 1700, top: 298, width: 1700, height: 900 });
  assert.deepEqual(r.geom.content, { dx: 8, dy: 106, width: 5136, height: 1416 }); assert.equal(r.geom.stale, undefined);
  w.wins.get(1).width = 4000;   // he made the AFOS window narrower since: the measurement belongs to another size
  const s = await w.handle({ id: 2, cmd: "dock.show", ...GEO, inner: { width: 3984, height: 1310 }, content: { dx: 8, dy: 106, width: 5136, height: 1416 } });
  console.log("stale:", JSON.stringify(s.geom));
  assert.equal(s.geom.stale, true, "AFOS measures again");
  assert.deepEqual(w.box(100), { left: 1700, top: 290, width: 1700, height: 900 }, "meanwhile the inference");
});

test("show restores, moves and activates; hide minimizes; the measured frame goes around the slot", async () => {
  const w = worker();
  const o = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  const sub = (await w.ctx.chrome.tabs.create({ windowId: o.window, url: "https://a.example/sub" })).id;   // a page the site opened
  assert.deepEqual(await w.handle({ id: 3, cmd: "dock.hide" }), { ok: true });
  assert.deepEqual(w.calls.at(-1), ["update", 100, { state: "minimized" }]);
  const n = w.calls.length;
  const r = await w.handle({ id: 4, cmd: "dock.show", ...GEO, win: o.window, tab: o.tab, insets: [7, 0, 7, 7] });
  assert.equal(r.ok, true);
  const after = w.calls.slice(n).map((c) => c[0] + (c[2] && c[2].state ? ":" + c[2].state : ""));
  console.log("show after hide:", after.join(", "));
  assert.ok(after.includes("update:normal") && after.includes("tabs.update"), after.join(","));
  assert.equal(w.tabs.get(o.tab).active, true, "the named tab of that window is in front"); assert.equal(w.tabs.get(sub).active, false);
  assert.deepEqual(w.box(100), { left: 1693, top: 290, width: 1714, height: 907 });
  const m = w.calls.length;
  const same = await w.handle({ id: 5, cmd: "dock.show", ...GEO, insets: [7, 0, 7, 7] });
  assert.equal(w.calls.slice(m).filter((c) => c[0] === "update").length, 0, "the same place again: nothing to do");
  assert.equal(same.geom, undefined, "no placement, no numbers to log");
});

test("two quick opens make two windows, never three; a show with no window says gone — he closed it, it never comes back", async () => {
  const w = worker({ createMs: 60 });
  await Promise.all([w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO }),
    w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO })]);
  assert.equal(creates(w).length, 2); assert.deepEqual(w.docked(), [100, 101]);
  await w.ctx.chrome.windows.remove(101);   // his click on the window's ×
  const r = await w.handle({ id: 3, cmd: "dock.show", ...GEO });
  assert.equal(r.ok, false); assert.equal(r.gone, true, "the one AFOS showed is closed: AFOS's chat goes back, no other pops up");
  assert.equal(creates(w).length, 2);
  assert.equal((await w.handle({ id: 4, cmd: "dock.show", ...GEO, win: 100 })).ok, true, "the other website is still there");
});

test("every change of the docked windows' tabs goes to AFOS as the whole list; a page a site opens, or he opens there, is that window's", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://www.youtube.com/", ...GEO });
  const b = await w.handle({ id: 2, cmd: "dock.show", open: "https://orf.at/", ...GEO });
  await sleep(120);
  const t = w.tabs.get(a.tab);
  Object.assign(t, { url: "https://www.youtube.com/watch?v=a", title: "A – YouTube" });
  w.fire("updated", t.id, { title: t.title }, { ...t });
  const sub = { id: 777, windowId: 100, url: "https://accounts.google.com/", title: "Sign in", active: false, openerTabId: a.tab };   // YouTube opened it
  w.tabs.set(777, sub); w.fire("created", { ...sub });
  w.fire("updated", 888, { title: "x" }, { id: 888, windowId: 1, url: AFOS, title: "x" });   // another window: nothing
  await sleep(120);
  const last = mirrors(w).at(-1);
  console.log("mirror:", JSON.stringify(last));
  assert.deepEqual(shape(last), [[100, [a.tab, 777]], [101, [b.tab]]]);
  assert.equal(last.current, 101);
  assert.deepEqual(last.windows[0].tabs.map((x) => [x.url, x.title]), [["https://www.youtube.com/watch?v=a", "A – YouTube"], ["https://accounts.google.com/", "Sign in"]]);
  assert.equal(w.opened(777), true, "a page in a docked window: the hands treat it as AFOS-opened");
  w.tabs.delete(777); w.fire("removed", 777, { windowId: 100, isWindowClosing: false });
  await sleep(120);
  assert.deepEqual(shape(mirrors(w).at(-1)), [[100, [a.tab]], [101, [b.tab]]]);
  await w.ctx.chrome.windows.remove(101);
  await sleep(120);
  assert.deepEqual(shape(mirrors(w).at(-1)), [[100, [a.tab]]]); assert.equal(mirrors(w).at(-1).current, null);
  assert.equal(w.dockWin(), null);
  await w.ctx.chrome.windows.remove(100);
  await sleep(120);
  // CFG-1449: which it shows, and which windows of its record it still waits for — none
  assert.deepEqual(mirrors(w).at(-1), { type: "event", event: "dock.tabs", windows: [], current: null, shown: [], pending: [] });
});

test("close takes the button's tabs (only the docked windows'); go loads the site in the marker page's tab", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "", ...GEO, marker: "AFOS dock 0123456789ab" });
  assert.equal(creates(w)[0][1].url, "chrome-extension://abcdefghijklmnop/dock.html#AFOS%20dock%200123456789ab");
  assert.deepEqual(await w.handle({ id: 2, cmd: "dock.go", tab: a.tab, url: "" }), { ok: true });
  assert.deepEqual(w.calls.at(-1), ["tabs.update", a.tab, { url: "chrome://newtab/" }]);
  await w.handle({ id: 3, cmd: "dock.go", tab: a.tab, url: "https://orf.at/" });
  assert.deepEqual(w.calls.at(-1), ["tabs.update", a.tab, { url: "https://orf.at/" }]);
  assert.equal((await w.handle({ id: 4, cmd: "dock.go", tab: 11, url: "https://x.example/" })).ok, false, "never a tab outside them");
  assert.equal((await w.handle({ id: 5, cmd: "dock.go", tab: a.tab, url: "javascript:alert(1)" })).ok, false);
  const b = await w.handle({ id: 6, cmd: "dock.show", open: "https://b.example/", ...GEO, marker: "AFOS dock 0123456789ac" });
  assert.deepEqual(await w.handle({ id: 7, cmd: "dock.go", tab: b.tab, url: "https://b.example/" }), { ok: true }, "the marker page of another docked window");
  assert.deepEqual(await w.handle({ id: 8, cmd: "dock.close", tabs: [b.tab, 11] }), { ok: true });
  assert.deepEqual(w.calls.find((c) => c[0] === "tabs.remove"), ["tabs.remove", [b.tab]], "the AFOS tab (11) is not the dock's");
  assert.deepEqual(w.docked(), [a.window], "its last tab gone: its window with it");
});

test("CFG-1444: a blank website in Edge opens Edge's own new-tab page, in Chrome Chrome's", async () => {
  const CHROME = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
  for (const [ua, want] of [[CHROME + " Edg/131.0.0.0", "edge://newtab/"], [CHROME, "chrome://newtab/"]]) {
    const w = worker({ ua });
    const a = await w.handle({ id: 1, cmd: "dock.show", open: "", ...GEO, marker: "AFOS dock 0123456789ab" });
    assert.deepEqual(await w.handle({ id: 2, cmd: "dock.go", tab: a.tab, url: "" }), { ok: true });
    assert.deepEqual(w.calls.at(-1), ["tabs.update", a.tab, { url: want }], ua);
  }
});

test("refusals: odd geometry, an odd area, marker or window, an address that is no http(s) — nothing is opened", async () => {
  const w = worker();
  for (const m of [{ cmd: "dock.show", open: "https://a.example/", ...GEO, slot: { left: 1, top: 2, width: "3", height: 4 } },
    { cmd: "dock.show", open: "https://a.example/", ...GEO, inner: { width: 5 } },
    { cmd: "dock.show", open: "https://a.example/", ...GEO, area: { left: 0, top: 0, width: "x", height: 4 } },
    { cmd: "dock.show", open: "file:///etc/passwd", ...GEO },
    { cmd: "dock.show", open: "https://a.example/", ...GEO, marker: "<script>" },
    { cmd: "dock.show", ...GEO, win: "100" },
    { cmd: "dock.nope" }]) {
    assert.equal((await w.handle({ id: 1, ...m })).ok, false, JSON.stringify(m));
  }
  assert.equal(creates(w).length, 0);
});

test("the windows are remembered across a worker restart; a new link gets the current tabs at once", async () => {
  const w = worker();
  await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO });
  await sleep(120);
  const v = reloaded(w, { session: w.store, tabBase: 600, winBase: 300 });   // the same browser and extension: its ids go on
  await sleep(20);
  assert.deepEqual(v.docked(), [100, 101]); assert.equal(v.dockWin(), 101);
  const r = await v.handle({ id: 3, cmd: "dock.show", open: "https://c.example/", ...GEO });
  assert.equal(r.window, 300);
  assert.equal(v.opened(500), true, "its tabs are still AFOS's");
  vm.runInContext("pushTabs()", v.ctx);
  await sleep(120);
  assert.deepEqual(mirrors(v).at(-1).windows.map((x) => x.tabs.map((t) => t.url)), [["https://a.example/"], ["https://b.example/"], ["https://c.example/"]]);
});

// ---- CFG-1388: the DEV reloaded the extension — "the refresh uncoupled the chrome windows somehow. they are still here but seem not
// to be linked to afos anymore". The link lived in chrome.storage.session, which a reload clears; now it is kept in
// chrome.storage.local and taken up again only after checking each window still holds AFOS's tabs — never on a bare id.
test("CFG-1388: an extension reload in the middle of a docked session keeps every window linked — its tabs, its stops, its place", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  const b = await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO });
  await w.handle({ id: 3, cmd: "dock.show", ...GEO, win: a.window });   // he went back to the first website
  await vm.runInContext(`markStopped(${b.tab}, USER_STOP)`, w.ctx);   // his Esc in a docked tab: only his Resume lifts it
  await sleep(120);
  const v = reloaded(w);   // storage.session is gone, the windows and their tabs are on screen with the same ids
  await sleep(30);
  assert.deepEqual(v.docked(), [100, 101], "the same windows, linked again"); assert.equal(v.dockWin(), 100, "the one AFOS shows");
  assert.equal(v.opened(a.tab), true); assert.equal(v.opened(b.tab), true);
  assert.deepEqual(plain(vm.runInContext(`[stopped.get(${b.tab}), mine.has(${b.tab})]`, v.ctx)), ["the user took over this tab", true], "his stop survives the reload");
  v.link(); vm.runInContext("pushTabs()", v.ctx);
  await sleep(120);
  const last = mirrors(v).at(-1);
  console.log("after reload:", JSON.stringify(last));
  assert.deepEqual(shape(last), [[100, [a.tab]], [101, [b.tab]]]); assert.equal(last.current, 100);
  assert.ok(last.windows.every((x) => x.relinked === undefined), "the same windows: Windows' owner link still holds, nothing to redo");
  const r = await v.handle({ id: 4, cmd: "dock.show", open: "https://c.example/", ...GEO });
  assert.equal(r.created, true); assert.equal(r.window, 200);
  assert.equal(v.wins.get(100).state, "minimized", "the one shown before steps aside, also after the reload");
});

test("CFG-1388: after a browser restart each window is found by its tabs' addresses — a stranger window with an old id is not it", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  const b = await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO });
  await w.ctx.chrome.tabs.create({ windowId: b.window, url: "https://b.example/sub", active: false });   // a page b opened
  await vm.runInContext(`markStopped(${b.tab}, USER_STOP)`, w.ctx);
  await sleep(120);
  // Chrome came back: new ids — the docked windows are now 300 (b) and 301 (a); window 100 and tab 500 are someone else's
  const v = worker({ local: w.disk, tabBase: 950, more: {
    wins: [{ id: 100, type: "normal", state: "normal", left: 0, top: 0, width: 900, height: 700 }, { id: 300, type: "normal", state: "normal", ...WANT },
      { id: 301, type: "normal", state: "normal", ...WANT }],
    tabs: [{ id: a.tab, windowId: 100, url: "https://stranger.example/", title: "his", active: true },
      { id: 900, windowId: 300, url: "https://b.example/", title: "B", active: true }, { id: 901, windowId: 300, url: "https://b.example/sub", title: "S", active: false },
      { id: 902, windowId: 301, url: "https://a.example/", title: "A", active: true }] } });
  await sleep(30);
  assert.deepEqual(v.docked().sort(), [300, 301], "found by their tabs' addresses, never by the old ids");
  assert.equal(v.dockWin(), 300, "the one AFOS showed last (b)");
  for (const t of [900, 901, 902]) assert.equal(v.opened(t), true);
  assert.equal(v.opened(a.tab), false, "the stranger's tab that has the old id is not AFOS's");
  assert.deepEqual(plain(vm.runInContext("[...stopped.keys()]", v.ctx)), [], "old stops name old tab ids: gone");
  v.link(); vm.runInContext("pushTabs()", v.ctx);
  await sleep(120);
  const last = mirrors(v).at(-1);
  assert.deepEqual(last.windows.map((x) => [x.id, x.relinked]).sort(), [[300, true], [301, true]], "new window handles: AFOS must make itself their owner again");
  vm.runInContext("pushTabs()", v.ctx);
  await sleep(120);
  assert.ok(mirrors(v).at(-1).windows.every((x) => x.relinked === undefined), "said once");
});

test("CFG-1388: no window holds exactly those tabs, or two do — nothing is linked; one that is restored later is found then", async () => {
  const w = worker();
  await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  await sleep(120);
  const twin = (id, tab) => ({ wins: [{ id, type: "normal", state: "normal", ...WANT }], tabs: [{ id: tab, windowId: id, url: "https://a.example/", title: "A", active: true }] });
  const two = worker({ local: w.disk, more: { wins: [...twin(300, 900).wins, ...twin(301, 901).wins], tabs: [...twin(300, 900).tabs, ...twin(301, 901).tabs] } });
  await sleep(30);
  assert.equal(two.dockWin(), null, "two candidates: neither is trusted"); assert.deepEqual(two.docked(), []);
  const other = worker({ local: w.disk, more: { wins: [{ id: 300, type: "normal", state: "normal", ...WANT }],
    tabs: [{ id: 900, windowId: 300, url: "https://a.example/", title: "A", active: true }, { id: 901, windowId: 300, url: "https://z.example/", title: "Z", active: false }] } });
  await sleep(30);
  assert.equal(other.dockWin(), null, "a window with one more tab is not it");
  const late = worker({ local: w.disk });   // session restore has not brought the window back yet
  await sleep(30);
  assert.equal(late.dockWin(), null);
  const t = twin(300, 900);
  late.wins.set(300, t.wins[0]); late.fire("winCreated", { ...t.wins[0] });
  late.tabs.set(900, t.tabs[0]); late.fire("created", { ...t.tabs[0] });
  await sleep(700);
  assert.equal(late.dockWin(), 300, "restored after the worker started: found when it came");
});

test("CFG-1388: the 0.9 extension's one-window record is taken up as one docked window — the reload that installs 0.10 keeps it", async () => {
  const rec = { win: 100, tabs: [[500, "https://a.example/"], [501, "https://b.example/"]], want: "shown", target: WANT, placed: WANT };
  const v = worker({ local: { dock: rec }, more: { wins: [{ id: 100, type: "normal", state: "normal", ...WANT }],
    tabs: [{ id: 500, windowId: 100, url: "https://a.example/", title: "A", active: true }, { id: 501, windowId: 100, url: "https://b.example/", title: "B", active: false }] } });
  await sleep(30);
  assert.deepEqual(v.docked(), [100]); assert.equal(v.dockWin(), 100);
  v.link(); vm.runInContext("pushTabs()", v.ctx);
  await sleep(120);
  assert.deepEqual(shape(mirrors(v).at(-1)), [[100, [500, 501]]], "its websites stay together, as Chrome sub-tabs of one AFOS tab");
  assert.equal(v.disk.dock.wins.length, 1, "kept in the new form");
});

test("CFG-1388: a window he closed is forgotten in storage too; a quitting browser that reports every window closed forgets none", async () => {
  const w = worker();
  await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO });
  await sleep(120);
  assert.deepEqual(w.disk.dock.wins.map((x) => x.win), [100, 101]);
  const q = worker();   // Chrome quits: it reports its windows closed one by one, and the worker goes with it
  await q.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  await q.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO });
  await sleep(120);
  await q.ctx.chrome.windows.remove(100);
  await sleep(300);
  assert.deepEqual(q.disk.dock.wins.map((x) => x.win), [100, 101], "within the moment a quit takes, the record keeps them");
  await w.ctx.chrome.windows.remove(101);   // his close of one website
  await sleep(2300);
  assert.deepEqual(w.disk.dock.wins.map((x) => x.win), [100], "his close is final");
  await w.ctx.chrome.windows.remove(100);
  await sleep(2300);
  assert.equal(w.disk.dock, null);
  const v = reloaded(w);
  await sleep(30);
  assert.equal((await v.handle({ id: 3, cmd: "dock.show", ...GEO })).gone, true);
});

// ---- CFG-1399: the DEV — "tabbed chrome windows should not be moveable by the user, nor maximizable or minimizable. but if we cannot
// prevent that, they should be reset to their correct positino in afos either on unexpected changes, or at least on a timer (but
// not every single second, dont forget performance)". Event-driven: a change Chrome reports, one look, put back at once.
test("CFG-1399: his move or minimize of the shown window is put back at once; AFOS's own moves never are", async () => {
  const w = worker();
  await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  await sleep(200);
  const before = moves(w).length;
  await w.handle({ id: 2, cmd: "dock.show", ...GEO, slot: { ...GEO.slot, left: 1800 } });   // AFOS's own move: the slot moved
  await sleep(300);
  assert.equal(moves(w).length, before + 1, "AFOS's own move: one update, no snap after it");
  const placed = w.box(100);
  Object.assign(w.wins.get(100), { left: 40, top: 30 }); w.fire("bounds", { ...w.wins.get(100) });   // he dragged it
  await sleep(300);
  assert.deepEqual(w.box(100), placed, "put back where AFOS had it");
  Object.assign(w.wins.get(100), { state: "maximized", left: 0, top: 0, width: 5120, height: 1400 }); w.fire("bounds", { ...w.wins.get(100), state: "normal" });   // the event's state is the old one
  await sleep(300);
  assert.equal(w.wins.get(100).state, "normal"); assert.deepEqual(w.box(100), placed, "a page that sends no area (an older AFOS): a maximize is put back too");
  w.wins.get(100).state = "minimized"; w.fire("focus", -1);   // a minimize moves no bounds: only the focus changes
  await sleep(300);
  assert.equal(w.wins.get(100).state, "normal"); assert.deepEqual(w.box(100), placed);
  const snaps = w.sent.filter((m) => m.event === "dock.snap");
  console.log("snaps:", JSON.stringify(snaps));
  assert.equal(snaps.length, 3);
  assert.deepEqual(snaps[0].from, { left: 40, top: 30, width: placed.width, height: placed.height }); assert.deepEqual(snaps[0].to, placed);
  assert.deepEqual(snaps.map((s) => s.state), ["normal", "maximized", "minimized"]);
  assert.equal(w.disk.dock.want, "shown"); assert.deepEqual(w.disk.dock.placed, placed);
});

test("CFG-1399: while AFOS has it hidden nothing is put back; Windows' own hide (CFG-1389) does not minimize; a hidden website is not watched", async () => {
  const w = worker();
  await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  await sleep(200);
  assert.deepEqual(await w.handle({ id: 2, cmd: "dock.hide", minimize: false }), { ok: true });
  assert.equal(w.wins.get(100).state, "normal", "AFOS's Windows helper hid it: no minimize, so no caption stub");
  assert.equal(w.disk.dock.want, "hidden");
  const n = moves(w).length;
  Object.assign(w.wins.get(100), { left: 40 }); w.fire("bounds", { ...w.wins.get(100) });
  await sleep(300);
  assert.equal(moves(w).length, n, "hidden: left alone");
  await w.handle({ id: 3, cmd: "dock.hide" });   // no helper: minimized as before
  assert.equal(w.wins.get(100).state, "minimized");
  w.fire("focus", 1);
  await sleep(300);
  assert.equal(w.wins.get(100).state, "minimized", "AFOS's own minimize is not undone");
  await w.handle({ id: 4, cmd: "dock.show", open: "https://b.example/", ...GEO });   // another website shown: the first one is not watched
  await sleep(200);
  const k = moves(w).length;
  Object.assign(w.wins.get(100), { state: "normal", left: 70 }); w.fire("bounds", { ...w.wins.get(100) });
  await sleep(300);
  assert.equal(moves(w).length, k, "only the window AFOS shows is put back");
});

test("CFG-1399: something that keeps moving it is let be after five tries in ten seconds, until AFOS places it again", async () => {
  const w = worker();
  await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  await sleep(200);
  for (let i = 0; i < 7; i++) { Object.assign(w.wins.get(100), { left: 10 + i }); w.fire("bounds", { ...w.wins.get(100) }); await sleep(250); }
  const snaps = w.sent.filter((m) => m.event === "dock.snap");
  assert.equal(snaps.filter((s) => s.to).length, 5); assert.equal(snaps.at(-1).gaveUp, true);
  assert.equal(w.wins.get(100).left, 16, "let be");
  await w.handle({ id: 2, cmd: "dock.show", ...GEO });   // AFOS places it again: the watch is back
  Object.assign(w.wins.get(100), { left: 3 }); w.fire("bounds", { ...w.wins.get(100) });
  await sleep(300);
  assert.equal(w.wins.get(100).left, WANT.left);
});

// ---- CFG-1409: the DEV — "also maximizing (p3) should pseudo maximize the chrome tab (or later also other applications) within afos,
// so that only top and bottom bar remain visible. restoring the window sends it back within the chat widget."
test("CFG-1409: his maximize fills AFOS between its top and bottom bar; maximizing again puts it back into the chat widget", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEOA });
  await sleep(200);
  assert.deepEqual(w.box(100), WANT, "first in the chat widget");
  Object.assign(w.wins.get(100), { state: "maximized", left: -8, top: -8, width: 5136, height: 1416 }); w.fire("bounds", { ...w.wins.get(100), state: "normal" });
  await sleep(300);
  console.log("maxed:", JSON.stringify(w.wins.get(100)));
  assert.equal(w.wins.get(100).state, "normal", "Chrome's own maximize would cover AFOS's bars: AFOS's area instead");
  assert.deepEqual(w.box(100), MAXED);
  assert.equal(w.disk.dock.wins[0].max, true, "kept with the link (an extension reload keeps it)");
  await sleep(120);
  assert.equal(mirrors(w).at(-1).windows[0].max, true, "AFOS learns it: its menus over that area make it step aside");
  w.wins.get(100).state = "minimized"; w.fire("focus", -1);   // a minimize stays blocked (CFG-1399): back to where AFOS has it
  await sleep(300);
  assert.equal(w.wins.get(100).state, "normal"); assert.deepEqual(w.box(100), MAXED);
  Object.assign(w.wins.get(100), { left: 300, top: 300 }); w.fire("bounds", { ...w.wins.get(100) });   // a move too
  await sleep(300);
  assert.deepEqual(w.box(100), MAXED);
  await w.handle({ id: 2, cmd: "dock.show", ...GEOA, at: { x: -8, y: -8 }, slot: { ...GEO.slot, left: 1800 } });   // AFOS redraws: it stays maximized
  assert.deepEqual(w.box(100), MAXED);
  await w.handle({ id: 3, cmd: "dock.hide", minimize: false }); await w.handle({ id: 4, cmd: "dock.show", ...GEOA, win: a.window });
  assert.deepEqual(w.box(100), MAXED, "hidden and shown again by AFOS (a menu over it): still maximized");
  Object.assign(w.wins.get(100), { state: "maximized", left: -8, top: -8, width: 5136, height: 1416 }); w.fire("bounds", { ...w.wins.get(100), state: "normal" });
  await sleep(300);
  assert.equal(w.wins.get(100).state, "normal");
  assert.deepEqual(w.box(100), WANT, "restored: back within the chat widget, where its slot is now");
  await sleep(120);
  assert.equal(mirrors(w).at(-1).windows[0].max, undefined);
  const snaps = w.sent.filter((m) => m.event === "dock.snap");
  console.log("snaps:", JSON.stringify(snaps));
  assert.deepEqual(snaps.map((s) => [s.state, s.max]), [["maximized", true], ["minimized", undefined], ["normal", undefined], ["maximized", false]]);
});

test("CFG-1409: the pseudo-maximize is the window's own — another website opens in the chat widget; the maximized one keeps it", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEOA });
  await sleep(200);
  Object.assign(w.wins.get(100), { state: "maximized" }); w.fire("bounds", { ...w.wins.get(100), state: "normal" });
  await sleep(300);
  assert.deepEqual(w.box(100), MAXED);
  await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEOA });
  assert.deepEqual(w.box(101), WANT);
  await w.handle({ id: 3, cmd: "dock.show", ...GEOA, win: a.window });
  assert.deepEqual(w.box(100), MAXED);
  const v = reloaded(w);   // an extension reload keeps it
  await sleep(30);
  v.link(); vm.runInContext("pushTabs()", v.ctx);
  await sleep(120);
  assert.deepEqual(mirrors(v).at(-1).windows.map((x) => [x.id, x.max]), [[100, true], [101, undefined]]);
});

// ---- CFG-1449 (afos-hands 0.13): the user — "having two or more websites open side by side is something every user will expect to
// work"; "web pages should NOT move between layout elements except if dragged by the user"; "on a fresh start we need to
// reconstruct what was open where it was open". A show or an open with keep steps no other window aside (AFOS hides the one of
// the same place itself); each shown window is watched and put back on ITS OWN slot; a hide names its window; the mirror says
// which windows it shows, the id a window found again after a browser restart had (was), and which windows of its record it still
// waits for (pending) — and once it gave up, that they are no longer pending; a reopened website gets its other tabs back.
const GEO2 = { ...GEO, slot: { left: 100, top: 200, width: 900, height: 700 } };
const WANT2 = { left: 100, top: 290, width: 900, height: 700 };
test("CFG-1449: keep — two websites on the screen at once, each on its own slot; a hide names its window; a plain hide hides every shown one", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO, keep: true });
  const b = await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO2, keep: true });
  console.log("side by side:", JSON.stringify([w.wins.get(a.window), w.wins.get(b.window)]));
  assert.deepEqual([w.wins.get(a.window).state, w.wins.get(b.window).state], ["normal", "normal"], "neither stepped aside");
  assert.deepEqual(w.box(a.window), WANT); assert.deepEqual(w.box(b.window), WANT2);
  await w.handle({ id: 3, cmd: "dock.show", ...GEO, win: a.window, keep: true });   // his click on a's button: b stays
  assert.equal(w.wins.get(b.window).state, "normal");
  await sleep(120);
  assert.deepEqual(mirrors(w).at(-1).shown, [a.window, b.window], "the mirror says which it shows");
  assert.deepEqual(await w.handle({ id: 4, cmd: "dock.hide", win: a.window }), { ok: true });
  assert.deepEqual([w.wins.get(a.window).state, w.wins.get(b.window).state], ["minimized", "normal"], "only the named one");
  await w.handle({ id: 5, cmd: "dock.show", ...GEO, win: a.window, keep: true });
  await w.handle({ id: 6, cmd: "dock.hide" });   // AFOS's page goes away
  assert.deepEqual([w.wins.get(a.window).state, w.wins.get(b.window).state], ["minimized", "minimized"], "every shown one");
  const old = worker();
  const x = await old.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  await old.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO2 });   // an AFOS before CFG-1449: no keep — it steps aside
  assert.equal(old.wins.get(x.window).state, "minimized");
});

test("CFG-1449: his move of either shown window is put back on that window's own slot", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO, keep: true });
  const b = await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO2, keep: true });
  await sleep(200);
  Object.assign(w.wins.get(a.window), { left: 40, top: 30 }); w.fire("bounds", { ...w.wins.get(a.window) });
  await sleep(300);
  Object.assign(w.wins.get(b.window), { left: 2000, top: 600 }); w.fire("bounds", { ...w.wins.get(b.window) });
  await sleep(300);
  w.wins.get(b.window).state = "minimized"; w.fire("focus", -1);
  await sleep(300);
  console.log("after his moves:", JSON.stringify([w.box(a.window), w.box(b.window), w.wins.get(b.window).state]));
  assert.deepEqual(w.box(a.window), WANT); assert.deepEqual(w.box(b.window), WANT2); assert.equal(w.wins.get(b.window).state, "normal");
  const snaps = w.sent.filter((m) => m.event === "dock.snap");
  assert.deepEqual(snaps.map((s) => [s.state, s.to]), [["normal", WANT], ["normal", WANT2], ["minimized", WANT2]]);
  await w.handle({ id: 3, cmd: "dock.hide", win: b.window, minimize: false });   // hidden by AFOS: b is let be now, a still watched
  Object.assign(w.wins.get(b.window), { left: 7 }); w.fire("bounds", { ...w.wins.get(b.window) });
  Object.assign(w.wins.get(a.window), { left: 9 }); w.fire("bounds", { ...w.wins.get(a.window) });
  await sleep(300);
  assert.equal(w.wins.get(b.window).left, 7); assert.equal(w.wins.get(a.window).left, WANT.left);
});

test("CFG-1449: after a browser restart the mirror names the old id of each window found again (was), and the ones still awaited (pending) until it gives up", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO, keep: true });
  const b = await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO2, keep: true });
  await sleep(120);
  // Chrome came back with a only (new id 300); b was not restored. A test copy shortens the wait (relinkMs)
  const v = worker({ local: { ...w.disk, relinkMs: 1000 }, more: { wins: [{ id: 300, type: "normal", state: "normal", ...WANT }],
    tabs: [{ id: 900, windowId: 300, url: "https://a.example/", title: "A", active: true }] } });
  await sleep(30);
  v.link(); vm.runInContext("pushTabs()", v.ctx);
  await sleep(120);
  const first = mirrors(v).at(-1);
  console.log("first mirror after the restart:", JSON.stringify(first));
  assert.deepEqual(first.windows.map((x) => [x.id, x.relinked, x.was]), [[300, true, a.window]]);
  assert.deepEqual(first.pending, [b.window], "b: still awaited");
  assert.deepEqual(first.shown, [300], "what AFOS showed before the restart is shown again");
  await sleep(1300);
  const after = mirrors(v).at(-1);
  assert.deepEqual(after.pending, [], "given up: AFOS may reopen it where it was");
  assert.ok(after.windows.every((x) => x.was === undefined && x.relinked === undefined), "said once");
});

// CFG-1607 (the DEV 2026-12-19 01:17: "afos self ersizing bug is back" / "when i started chrome just now it immediately resized
// itself"): a window found again after a browser restart is where CHROME put it, not where AFOS's last placement (in the old
// browser) left it — its maximized state is no maximize of his. It is not put back, nor pseudo-maximized, nor toggled by each
// later maximize, until AFOS places it again; from then on the watch of CFG-1399 / CFG-1409 is as before.
test("CFG-1607: a window found again after a browser restart, restored maximized, is not snapped or toggled until AFOS places it", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEOA });
  await sleep(200);
  assert.equal(w.disk.dock.wins[0].want, "shown");
  const MAXWIN = { state: "maximized", left: -8, top: -8, width: 5136, height: 1408 };
  const v = worker({ local: w.disk, more: { wins: [{ id: 300, type: "normal", ...MAXWIN }],
    tabs: [{ id: 900, windowId: 300, url: "https://a.example/", title: "A", active: true }] } });
  await sleep(30);
  v.link();
  assert.deepEqual(v.docked(), [300]);
  for (let i = 0; i < 3; i++) {   // Chrome's start, then each maximize: focus and bounds events
    v.fire("focus", 300); v.fire("bounds", { ...v.wins.get(300), state: "normal" });
    await sleep(300);
    Object.assign(v.wins.get(300), MAXWIN);
  }
  const snaps = v.sent.filter((m) => m.event === "dock.snap");
  console.log("snaps after the restart:", JSON.stringify(snaps));
  assert.deepEqual(snaps, [], "no dock.snap: nothing of his was put back");
  assert.deepEqual(moves(v).filter((c) => c[1] === 300), [], "Chrome's window is left where Chrome put it");
  assert.equal(plain(vm.runInContext("docks.get(300).max", v.ctx)), false, "never pseudo-maximized by Chrome's restore");
  await v.handle({ id: 2, cmd: "dock.show", ...GEOA, win: 300 });   // AFOS places it again: in its slot, normal
  assert.equal(v.wins.get(300).state, "normal");
  assert.deepEqual(v.box(300), WANT);
  assert.deepEqual(v.sent.filter((m) => m.event === "dock.snap"), [], "AFOS's own placement is no toggle");
  Object.assign(v.wins.get(300), MAXWIN); v.fire("bounds", { ...v.wins.get(300), state: "normal" });   // now his maximize: CFG-1409
  await sleep(300);
  assert.deepEqual(v.box(300), MAXED);
  assert.deepEqual(v.sent.filter((m) => m.event === "dock.snap").map((s) => [s.state, s.max]), [["maximized", true]]);
  assert.ok(a.window !== 300);
});

test("CFG-1449: a website reopened where it was gets its other tabs too — behind the one he looked at", async () => {
  const w = worker();
  const r = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/two", tabs: ["https://a.example/", "javascript:x", "https://a.example/three"], ...GEO, keep: true });
  const tabs = [...w.tabs.values()].filter((t) => t.windowId === r.window);
  console.log("reopened:", JSON.stringify(tabs.map((t) => [t.url, t.active])));
  assert.deepEqual(tabs.map((t) => [t.url, t.active]), [["https://a.example/two", true], ["https://a.example/", false], ["https://a.example/three", false]]);
  for (const t of tabs) assert.equal(w.opened(t.id), true, "AFOS's tabs, for the hands");
  assert.equal((await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", tabs: "x", ...GEO })).ok, false, "tabs: a list of addresses");
});

// ---- CFG-1401 part 2, the live fault of 2026-12-10 (afos-hands 0.10): the DEV's "+" › Website opened a window AFOS placed and
// owned, while the server's mirror stayed {"tabs": [], "windows": []} — no website button; after his extension reload the hands
// log read unpaired → paired → pairing refused. The AFOS end of the link here pairs as aos/hands.py does — hello → welcome →
// the extension's auth → ready — and, as there, ANY other message read where the auth is due is a refused pairing (closed
// with 4401). After ready it keeps the events per socket and can send commands, as the server's relay does.
const TOKEN = "t0ken-for-the-fake-link", SERVER = "ws://127.0.0.1:8431/api/hands";
function afosLink({ welcomeMs = 1 } = {}) {
  const socks = [], refused = [], events = [], replies = [], hellos = [];
  const hmac = (text) => createHmac("sha256", TOKEN).update(text).digest("hex");
  class FakeSocket {
    constructor(url) {
      this.url = url; this.readyState = 0; this.n = socks.push(this) - 1; this.stage = "hello";
      setTimeout(() => { if (this.readyState !== 0) return; this.readyState = 1; if (this.onopen) this.onopen(); }, 1);
    }
    send(s) {
      if (this.readyState !== 1) throw new Error("InvalidStateError: not open");
      const m = JSON.parse(s);
      if (this.stage === "hello") {
        if (m.type !== "hello") return this.refuse(m);
        hellos.push(m);
        this.stage = "auth"; this.nonce = "afos" + String(this.n).padStart(12, "0");
        setTimeout(() => this.to({ type: "welcome", proof: hmac("server:" + m.nonce), nonce: this.nonce }), welcomeMs);
        return;
      }
      if (this.stage === "auth") {   // the server reads the next message as the auth reply, whenever it comes
        if (m.type === "auth" && m.proof === hmac("client:" + this.nonce)) {
          this.stage = "ready"; this.to({ type: "ready", policy: { never_stored: [], afos_origins: [AFOS] } }); return;
        }
        return this.refuse(m);
      }
      if (this.stage !== "ready") return;
      if (m.id !== undefined) replies.push(m);
      else if (m.type === "event") events.push({ sock: this.n, ...m });
    }
    refuse(m) { refused.push({ sock: this.n, got: m.type === "event" ? m.event : m.type }); this.stage = "refused"; this.close(4401); }
    to(m) { setTimeout(() => { if (this.readyState === 1 && this.onmessage) this.onmessage({ data: JSON.stringify(m) }); }, 1); }
    close(code = 1000) { if (this.readyState >= 2) return; this.readyState = 3; setTimeout(() => { if (this.onclose) this.onclose({ code }); }, 1); }
  }
  const paired = () => socks.filter((s) => s.stage === "ready" && s.readyState === 1);
  // a command as the server's relay sends it, on the one paired link; → the extension's answer
  const command = async (m) => {
    const [s] = paired();
    if (!s) return null;
    const id = 1000 + replies.length + events.length;
    s.to({ id, ...m });
    for (let i = 0; i < 100; i++) { const r = replies.find((x) => x.id === id); if (r) return r; await sleep(10); }
    return null;
  };
  return { FakeSocket, socks, refused, events, paired, command, hellos };
}
const tabsEvents = (L) => L.events.filter((e) => e.event === "dock.tabs");

test("CFG-1443: the hello tells AFOS which afos-hands runs — its manifest's version — so AFOS can say when it is older than ships", async () => {
  const L = afosLink();
  worker({ local: { server: SERVER, token: TOKEN }, WS: L.FakeSocket });
  await sleep(200);
  console.log("hellos:", JSON.stringify(L.hellos));
  assert.equal(L.paired().length, 1, "paired");
  assert.equal(L.hellos.length, 1);
  assert.equal(L.hellos[0].version, MANIFEST.version);
  assert.match(MANIFEST.version, /^\d+(\.\d+){0,3}$/);
});

test("CFG-1401: two connects at once (an install or a browser start; the token saved meanwhile) leave one paired link — every dock.tabs goes out on it", async () => {
  const L = afosLink();
  const w = worker({ local: { server: SERVER, token: TOKEN }, WS: L.FakeSocket, slowToken: 60 });
  w.fire("installed", { reason: "update" });   // Chrome's onInstalled at an install or reload, beside the worker's own start
  w.fire("storage", { token: { newValue: TOKEN } }, "local");   // the options page saved the token again meanwhile
  await sleep(400);
  const state = (await w.ctx.chrome.storage.local.get("state")).state;
  const r = await L.command({ cmd: "dock.show", open: "", ...GEO });   // "+" › Website, relayed by the server
  await sleep(200);
  const told = tabsEvents(L).at(-1);
  console.log("sockets:", L.socks.length, "paired:", L.paired().map((s) => s.n), "refused:", JSON.stringify(L.refused),
    "state:", state && state.state, "dock.tabs:", JSON.stringify(tabsEvents(L).map((e) => [e.sock, e.windows.map((x) => x.id)])));
  assert.deepEqual(L.refused, [], "no pairing refused: nothing but the pairing went out on a socket before it was paired");
  assert.equal(L.paired().length, 1, "one paired link");
  assert.equal(state && state.state, "connected", "the options page says what the link is");
  assert.equal(r && r.ok, true, `the open answered: ${JSON.stringify(r)}`);
  assert.ok(told && told.sock === L.paired()[0].n && told.windows.some((x) => x.id === r.window),
    `the new window reached AFOS on the paired link — dock.tabs seen: ${JSON.stringify(tabsEvents(L))}`);
});

test("CFG-1401: after a reload or worker restart, a docked window found again is told to AFOS only once the link is paired — never in its handshake", async () => {
  const L = afosLink({ welcomeMs: 150 });   // a busy server: its welcome comes after the worker found its docked window again
  const kept = { wins: [{ win: 100, tabs: [[500, "https://a.example/"]], cur: true }], want: "shown", target: WANT, placed: WANT };
  const w = worker({ local: { server: SERVER, token: TOKEN, dock: kept }, WS: L.FakeSocket,
    more: { wins: [{ id: 100, type: "normal", state: "normal", ...WANT }], tabs: [{ id: 500, windowId: 100, url: "https://a.example/", active: true, title: "A" }] } });
  await sleep(500);
  console.log("sockets:", L.socks.length, "paired:", L.paired().map((s) => s.n), "refused:", JSON.stringify(L.refused),
    "dock.tabs:", JSON.stringify(tabsEvents(L).map((e) => [e.sock, e.windows.map((x) => x.id)])));
  assert.deepEqual(w.docked(), [100], "the window is linked again");
  assert.deepEqual(L.refused, [], "no pairing refused: the window found again waited for the link");
  assert.equal(L.socks.length, 1, "paired at the first try — no refused attempt and no reconnect");
  const told = tabsEvents(L).at(-1);
  assert.ok(told && told.sock === 0 && told.windows.some((x) => x.id === 100), `AFOS learned the docked window: ${JSON.stringify(tabsEvents(L))}`);
});

test("CFG-1388: a marker page for the Windows helper after a restart — in the named window a moment, then gone, his tab in front again", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO });
  const sub = (await w.ctx.chrome.tabs.create({ windowId: a.window, url: "https://a.example/sub", active: false })).id;
  const b = await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO });
  await sleep(120);
  const m = await w.handle({ id: 4, cmd: "dock.mark", marker: "AFOS dock 0123456789ab", win: a.window });
  assert.equal(m.ok, true);
  const mt = w.tabs.get(m.tab);
  assert.equal(mt.url, "chrome-extension://abcdefghijklmnop/dock.html#AFOS%20dock%200123456789ab"); assert.equal(mt.active, true);
  assert.equal(mt.windowId, a.window, "in the window named, not the one AFOS shows");
  await sleep(120);
  assert.ok(!mirrors(w).at(-1).windows.some((x) => x.tabs.some((t) => t.id === m.tab)), "never a website button");
  assert.deepEqual(await w.handle({ id: 5, cmd: "dock.unmark", tab: m.tab }), { ok: true });
  assert.equal(w.tabs.has(m.tab), false); assert.equal(w.tabs.get(a.tab).active, true); assert.equal(w.tabs.get(sub).active, false);
  const m2 = await w.handle({ id: 6, cmd: "dock.mark", marker: "AFOS dock 0123456789ac" });   // no window named: the one AFOS shows
  assert.equal(w.tabs.get(m2.tab).windowId, b.window);
  await w.handle({ id: 7, cmd: "dock.unmark", tab: m2.tab });
  assert.equal((await w.handle({ id: 8, cmd: "dock.mark", marker: "<script>" })).ok, false);
  assert.equal((await w.handle({ id: 9, cmd: "dock.mark", marker: "AFOS dock 0123456789ad", win: 1 })).ok, false, "never AFOS's own window");
  assert.equal((await w.handle({ id: 10, cmd: "dock.unmark", tab: a.tab })).ok, false, "only the marker tab");
  assert.equal(w.tabs.has(a.tab), true);
});

// CFG-1808 (the owner 2026-12-29: "it would be nice for afos to take back it's old windows after a crash or new windows started from the
// already pseudo-embedded browser, just not hide them"; "Always inside it's source widget"). The wait for a window not restored
// yet had its deadline only in a setTimeout, which dies with the MV3 worker: every worker start waited RELINK_MS afresh, so a
// window he restored from History hours later was still taken for the old one (and hidden). Its deadline is kept in the record now.
const restoredWin = (w, id, urls, extra = {}) => {
  const x = { id, type: "normal", state: "normal", left: 10, top: 10, width: 1200, height: 800, ...extra };
  w.wins.set(id, x);
  urls.forEach((u, i) => w.tabs.set(id * 10 + i, { id: id * 10 + i, windowId: id, url: u, title: "", active: i === 0, ...(extra.opener ? { openerTabId: extra.opener } : {}) }));
  return x;
};
test("CFG-1808: the wait for a window not restored yet keeps its deadline across a worker restart — past it, the wait is dropped, never begun again", async () => {
  const w = worker();
  await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO, keep: true });
  const b = await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO2, keep: true });
  await sleep(120);
  const aBack = { wins: [{ id: 300, type: "normal", state: "normal", ...WANT }], tabs: [{ id: 900, windowId: 300, url: "https://a.example/", title: "A", active: true }] };
  const v = worker({ local: { ...w.disk, relinkMs: 60000 }, more: aBack });   // the browser came back with a only
  await sleep(150);
  const kept = v.disk.dock.wins.find((x) => x.win === b.window), now = Date.now();
  console.log("the awaited window as kept:", JSON.stringify(kept));
  assert.ok(Number.isFinite(kept.until) && kept.until > now + 50000 && kept.until <= now + 60000, "its deadline is in the record");
  const v2 = worker({ local: v.disk, more: aBack });   // the worker restarts: the same deadline, not a new one
  await sleep(150);
  assert.equal(v2.disk.dock.wins.find((x) => x.win === b.window).until, kept.until);
  const past = JSON.parse(JSON.stringify(v2.disk));
  past.dock.wins.find((x) => x.win === b.window).until = Date.now() - 1;
  const v3 = worker({ local: past, more: aBack });
  restoredWin(v3, 301, ["https://b.example/"]);   // a window with b's address, there when the worker starts
  await sleep(150);
  assert.ok(!v3.docked().includes(301), "past its deadline: never taken for the old window");
  v3.link(); vm.runInContext("pushTabs()", v3.ctx);
  await sleep(120);
  assert.deepEqual(mirrors(v3).at(-1).pending, [], "no longer awaited: AFOS may reopen it where it was");
  assert.ok(!v3.disk.dock.wins.some((x) => x.win === b.window), "and gone from the record");
});

test("CFG-1808: a new window opened from a docked browser (a History restore, a link into a new window) is AFOS's — told with the window it came from", async () => {
  const w = worker();
  const a = await w.handle({ id: 1, cmd: "dock.show", open: "https://a.example/", ...GEO, keep: true });
  await sleep(50);
  w.fire("focus", a.window);   // he works in the docked browser
  const r = restoredWin(w, 300, ["https://x.example/", "https://y.example/"]);   // Chrome restores his old window from History
  w.fire("winCreated", { ...r }); w.fire("focus", 300);
  await sleep(700);
  assert.ok(w.docked().includes(300), "taken back"); assert.equal(w.opened(3000), true); assert.equal(w.opened(3001), true);
  const told = (id) => mirrors(w).find((m) => m.windows.some((x) => x.id === id)).windows.find((x) => x.id === id);   // the first telling
  assert.equal(told(300).from, a.window, "AFOS hears which docked window it came from");
  vm.runInContext("pushTabs()", w.ctx);
  await sleep(120);
  assert.equal(mirrors(w).at(-1).windows.find((x) => x.id === 300).from, undefined, "said once");
  w.fire("focus", 1);   // a link opened into a new window: its opener tab is in the docked window, wherever the focus was
  const l = restoredWin(w, 301, ["https://z.example/"], { opener: a.tab });
  w.fire("winCreated", { ...l });
  await sleep(700);
  assert.ok(w.docked().includes(301));
  assert.equal(told(301).from, a.window);
  const b = await w.handle({ id: 2, cmd: "dock.show", open: "https://b.example/", ...GEO2, keep: true });   // AFOS's own new window
  w.fire("winCreated", { ...w.wins.get(b.window) });
  w.fire("focus", 1);   // from AFOS's own window: not a docked browser's
  w.fire("winCreated", { ...restoredWin(w, 302, ["https://n.example/"]) });
  w.fire("focus", a.window);   // a popup (a sign-in) is no website of its own
  w.fire("winCreated", { ...restoredWin(w, 303, ["https://p.example/"], { type: "popup" }) });
  // a window opened in the background (an extension's chrome://extensions, focused: false) while the docked browser has the focus
  w.fire("winCreated", { ...restoredWin(w, 304, ["chrome://extensions/"]), focused: false });
  await sleep(700);
  assert.ok(![302, 303, 304].some((id) => w.docked().includes(id)), JSON.stringify(w.docked()));
  assert.equal(told(b.window).from, undefined, "AFOS's own window came from nowhere");
});
