// The afos-hands service worker with TWO AFOS servers at once, and in the Z8 browser's viewer mode (CFG-1302 S3, design §2.3–2.4).
// the user 2026-12-18 (Q-AFOS-PORT "8433"): AFOS runs twice side by side for a while — WSL's on the PC's :8431, the Z8's through a
// forward on :8433 — "so i can use both in parallel until i trust the z8 route fully"; on which one controls the PC's Chrome:
// "cant each have his own chrome window(s)?". So the PC's extension pairs with both at once, each with its own token, and every
// docked window belongs to the server that opened it: its dock.* commands, its dock.tabs mirror, its dock.snap and the stops in
// its tabs go to that server alone; the hands of one never act in the other's tabs. In the Z8 browser (neko) the broker says
// mode "viewer" at `ready`: one screen and its tabs — a website button is a tab brought to the front, "+" a new tab, × closes
// tabs; no window placement at all. Its pairing comes from a managed policy (chrome.storage.managed), not the options page.
// The worker runs in a node vm with a fake `chrome` and fake AFOS servers speaking the real pairing (HMAC over both nonces).
// node --test prototypes/aos-shell/tests/hands_multi.test.mjs (tests/test_hands_multi_js.py runs it inside pytest).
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
const MANIFEST = JSON.parse(readFileSync(join(extDir, "manifest.json"), "utf-8"));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const plain = (x) => JSON.parse(JSON.stringify(x));
const hmac = (token, text) => createHmac("sha256", token).update(text).digest("hex");
const WSL = "http://127.0.0.1:8431", Z8F = "http://127.0.0.1:8433";   // the two AFOS pages at the PC
const URL_WSL = "ws://127.0.0.1:8431/api/hands", URL_Z8F = "ws://127.0.0.1:8433/api/hands";
// two AFOS windows side by side on the 5120×1440 screen, each maximized on its own half, each showing its AFOS
const WINS = [{ id: 1, type: "normal", state: "normal", left: 0, top: 0, width: 2560, height: 1416 },
  { id: 2, type: "normal", state: "normal", left: 2560, top: 0, width: 2560, height: 1416 }];
const AFOS_TABS = [{ id: 11, windowId: 1, url: WSL + "/", active: true, title: "AFOS (WSL)" },
  { id: 12, windowId: 2, url: Z8F + "/", active: true, title: "AFOS (Z8)" }];
const SLOT = { slot: { left: 800, top: 200, width: 1200, height: 800 }, inner: { width: 2560, height: 1310 } };

// An AFOS server's end of the link: proves its token, says ready (its origins, its mode), records events, sends commands.
function afos(origin, token, mode = "window") {
  const s = { origin, token, mode, events: [], paired: false, refused: false, sock: null, waits: new Map(), next: 100 };
  s.cmd = (body) => new Promise((res) => { const id = s.next++; s.waits.set(id, res); s.sock._deliver({ id, ...body }); });
  s.got = (name) => s.events.filter((e) => e.event === name);
  return s;
}
function fakeWS(servers, opened) {
  return class {
    constructor(url) {
      this.url = url; this.readyState = 0; opened.push(url);
      const srv = servers[url.replace(/\?.*$/, "")];
      this.srv = srv; let stage = "hello", mine = "s" + Math.random().toString(16).slice(2, 18);
      this._deliver = (m) => setTimeout(() => this.onmessage && this.onmessage({ data: JSON.stringify(m) }), 0);
      this._recv = (m) => {
        if (!srv) return;
        if (stage === "hello" && m.type === "hello") { stage = "auth"; this._deliver({ type: "welcome", nonce: mine, proof: hmac(srv.token, "server:" + m.nonce) }); return; }
        if (stage === "auth" && m.type === "auth") {
          if (m.proof !== hmac(srv.token, "client:" + mine)) { srv.refused = true; this.close(4401, "pairing token mismatch"); return; }
          stage = "ready"; srv.paired = true; srv.sock = this;
          this._deliver({ type: "ready", mode: srv.mode, policy: { never_stored: [], afos_origins: [srv.origin] } }); return;
        }
        if (m.type === "event") srv.events.push(m);
        else if (m.id !== undefined && srv.waits.has(m.id)) { const f = srv.waits.get(m.id); srv.waits.delete(m.id); f(m); }
      };
      setTimeout(() => { if (!srv) { this.readyState = 3; this.onclose && this.onclose({ code: 1006 }); return; } this.readyState = 1; this.onopen && this.onopen(); }, 0);
    }
    send(s) { if (this.readyState === 1) this._recv(JSON.parse(s)); }
    close(code = 1000) { if (this.readyState === 3) return; this.readyState = 3; setTimeout(() => this.onclose && this.onclose({ code }), 0); }
  };
}

function worker({ local = {}, managed = null, servers = {}, wins = WINS, tabs: tabList = AFOS_TABS } = {}) {
  const hooks = {}, opened = [], calls = [], wmap = new Map(wins.map((w) => [w.id, { ...w }])), tmap = new Map(tabList.map((t) => [t.id, { ...t }]));
  let nextWin = 100, nextTab = 500;
  const listener = (name) => ({ addListener(f) { (hooks[name] ||= []).push(f); }, removeListener() {} });
  const fire = (name, ...a) => (hooks[name] || []).forEach((f) => f(...a));
  const area = (o) => ({ get: async (keys) => Object.fromEntries([].concat(keys ?? Object.keys(o)).filter((k) => k in o).map((k) => [k, plain(o[k])])),
    set: async (x) => { Object.assign(o, plain(x)); } });
  const populated = (x, q) => ({ ...x, ...(q && q.populate ? { tabs: [...tmap.values()].filter((t) => t.windowId === x.id).map((t) => ({ ...t })) } : {}) });
  const newTab = (windowId, url, active = true) => {
    const t = { id: nextTab++, windowId, url: url || "chrome://newtab/", title: url ? "" : "New Tab", active };
    if (active) for (const x of tmap.values()) if (x.windowId === windowId) x.active = false;
    tmap.set(t.id, t); return t;
  };
  const disk = plain(local);
  const chrome = {
    tabs: { onCreated: listener("created"), onRemoved: listener("removed"), onUpdated: listener("updated"), onActivated: listener("activated"),
      onAttached: listener("attached"), onDetached: listener("detached"),
      query: async (q = {}) => [...tmap.values()].filter((t) => (q.windowId === undefined || t.windowId === q.windowId) && (q.active === undefined || t.active === q.active)).map((t) => ({ ...t })),
      get: async (id) => { if (!tmap.has(id)) throw new Error("No tab"); return { ...tmap.get(id), status: "complete" }; },
      getZoom: async (id) => { calls.push(["getZoom", id]); return 1; },
      create: async (o) => { calls.push(["tabs.create", plain(o)]); const t = newTab(o.windowId ?? [...wmap.keys()][0], o.url, o.active !== false); fire("created", { ...t }); return { ...t }; },
      update: async (id, p) => { calls.push(["tabs.update", id, plain(p)]); const t = tmap.get(id); if (!t) throw new Error("No tab");
        if (p.active) for (const x of tmap.values()) if (x.windowId === t.windowId) x.active = x.id === id; if (p.url) t.url = p.url; return { ...t }; },
      remove: async (ids) => { calls.push(["tabs.remove", plain([].concat(ids))]);
        for (const id of [].concat(ids)) { const t = tmap.get(id); if (!t) continue; tmap.delete(id);
          const last = ![...tmap.values()].some((x) => x.windowId === t.windowId);
          fire("removed", id, { windowId: t.windowId, isWindowClosing: last });
          if (last && wmap.has(t.windowId)) { wmap.delete(t.windowId); fire("winRemoved", t.windowId); } } } },
    windows: { onRemoved: listener("winRemoved"), onCreated: listener("winCreated"), onBoundsChanged: listener("bounds"), onFocusChanged: listener("focus"),
      getAll: async (q = {}) => [...wmap.values()].filter((x) => !q.windowTypes || q.windowTypes.includes(x.type)).map((x) => populated(x, q)),
      create: async (o) => { calls.push(["windows.create", plain(o)]);
        const w = { id: nextWin++, type: o.type || "normal", state: "normal", left: 0, top: 0, width: 1600, height: 1000 };
        wmap.set(w.id, w); const t = newTab(w.id, o.url); return { ...w, tabs: [{ ...t }] }; },
      get: async (id, q) => { if (!wmap.has(id)) throw new Error(`No window with id: ${id}.`); return populated(wmap.get(id), q); },
      update: async (id, p) => { calls.push(["windows.update", id, plain(p)]); if (!wmap.has(id)) throw new Error("gone"); Object.assign(wmap.get(id), p); return { ...wmap.get(id) }; },
      remove: async (id) => { wmap.delete(id); fire("winRemoved", id); } },
    storage: { onChanged: listener("storage"), session: area({}), local: area(disk), ...(managed ? { managed: area(managed) } : {}) },
    runtime: { onStartup: listener("startup"), onInstalled: listener("installed"), onMessage: listener("message"),
      getURL: (p) => "chrome-extension://abcdefghijklmnop/" + p, id: "abcdefghijklmnop", getManifest: () => plain(MANIFEST) },
    scripting: { executeScript: async () => [] },
    declarativeNetRequest: { getSessionRules: async () => [], updateSessionRules: async () => {} },
    webRequest: { onErrorOccurred: listener("netError") },
  };
  const policy = JSON.parse(readFileSync(join(extDir, "policy.json"), "utf-8"));
  const fetch = async (u) => { if (!String(u).endsWith("/policy.json")) throw new Error("offline"); return { json: async () => policy }; };
  const unref = (t) => { if (t && t.unref) t.unref(); return t; };
  const ctx = vm.createContext({ chrome, console, TextEncoder, crypto: globalThis.crypto, setTimeout: (...a) => unref(setTimeout(...a)), clearTimeout,
    setInterval: (...a) => unref(setInterval(...a)), clearInterval, URL, fetch, WebSocket: fakeWS(servers, opened) });
  ctx.importScripts = (...files) => { for (const f of files) vm.runInContext(readFileSync(join(extDir, f), "utf-8"), ctx); };
  vm.runInContext(SOURCE, ctx);
  return { ctx, calls, opened, wins: wmap, tabs: tmap, fire, disk };
}
const until = async (f, ms = 1500) => { for (let t = 0; t < ms; t += 10) { if (f()) return true; await sleep(10); } return false; };
const lastMirror = (s) => s.got("dock.tabs").at(-1);
const mirrorWins = (s) => (lastMirror(s) ? lastMirror(s).windows.map((w) => w.id) : null);

function two() {
  const a = afos(WSL, "token-of-wsl"), b = afos(Z8F, "token-of-the-z8-afos");
  const w = worker({ local: { server: URL_WSL, token: a.token, server2: URL_Z8F, token2: b.token }, servers: { [URL_WSL]: a, [URL_Z8F]: b } });
  return { a, b, w };
}

test("two AFOS servers: the worker pairs with both at once, each with its own token; a wrong token on one leaves the other paired", async () => {
  const { a, b, w } = two();
  assert.ok(await until(() => a.paired && b.paired), "both paired");
  assert.deepEqual([...w.opened].sort(), [URL_WSL, URL_Z8F]);
  const c = afos(WSL, "the-right-token"), d = afos(Z8F, "z8-token");
  const v = worker({ local: { server: URL_WSL, token: "a-stale-token", server2: URL_Z8F, token2: d.token }, servers: { [URL_WSL]: c, [URL_Z8F]: d } });
  // the stale token cannot check the server's proof: the extension refuses the server (as the server would refuse it)
  assert.ok(await until(() => d.paired && ((v.disk.states || {})[URL_WSL] || {}).state === "refused"), "one refused, the other paired");
  assert.equal(c.paired, false);
  const st = plain(v.disk.states || {});
  assert.equal(st[URL_Z8F] && st[URL_Z8F].state, "connected", "each link's own state for the options page");
  assert.equal(st[URL_WSL] && st[URL_WSL].state, "refused");
});

test("each AFOS its own Chrome windows: dock.show docks over THAT AFOS's tab, and only the owner hears of the window or may move it", async () => {
  const { a, b, w } = two();
  await until(() => a.paired && b.paired);
  const ra = await a.cmd({ cmd: "dock.show", open: "https://a.example/", ...SLOT, at: { x: 10, y: 10 } });
  const rb = await b.cmd({ cmd: "dock.show", open: "https://b.example/", ...SLOT, at: { x: 2570, y: 10 } });
  assert.equal(ra.ok, true, JSON.stringify(ra)); assert.equal(rb.ok, true, JSON.stringify(rb));
  assert.notEqual(ra.window, rb.window);
  const zooms = w.calls.filter((c) => c[0] === "getZoom").map((c) => c[1]);
  assert.deepEqual(zooms, [11, 12], "each docks over its own AFOS tab: WSL's in window 1, the Z8's in window 2");
  assert.equal(w.wins.get(rb.window).left, 2560 + 800, "the Z8 AFOS's website sits in the Z8 AFOS's window");
  await until(() => mirrorWins(a) && mirrorWins(b) && mirrorWins(a).length && mirrorWins(b).length);
  await sleep(120);
  assert.deepEqual(mirrorWins(a), [ra.window], "WSL's AFOS sees only its own window");
  assert.deepEqual(mirrorWins(b), [rb.window], "the Z8 AFOS sees only its own window");
  // the other's window: not found for it — neither shown, nor marked, nor its tabs closed
  const steal = await b.cmd({ cmd: "dock.show", win: ra.window, ...SLOT, at: { x: 2570, y: 10 } });
  assert.equal(steal.ok, false); assert.equal(steal.gone, true);
  assert.equal((await b.cmd({ cmd: "dock.mark", win: ra.window, marker: "AFOS dock 0123456789ab" })).ok, false);
  await b.cmd({ cmd: "dock.close", tabs: [ra.tab] });
  assert.ok(w.tabs.has(ra.tab), "the Z8 AFOS cannot close WSL's website");
  await b.cmd({ cmd: "dock.hide" });   // its page went away: hides ITS windows only
  assert.notEqual(w.wins.get(ra.window).state, "minimized");
  assert.equal(w.wins.get(rb.window).state, "minimized");
  await a.cmd({ cmd: "dock.close", tabs: [ra.tab] });
  assert.ok(!w.tabs.has(ra.tab), "its owner can");
});

test("his maximize on a window, a stop in its tab: told to the owner only", async () => {
  const { a, b, w } = two();
  await until(() => a.paired && b.paired);
  const rb = await b.cmd({ cmd: "dock.show", open: "https://b.example/", ...SLOT, area: { left: 0, top: 44, width: 2560, height: 1218 }, at: { x: 2570, y: 10 } });
  assert.equal(rb.ok, true);
  w.wins.get(rb.window).state = "maximized";   // his maximize on the Z8 AFOS's window
  w.fire("bounds", { ...w.wins.get(rb.window) });
  assert.ok(await until(() => b.got("dock.snap").length > 0), "the owner hears it");
  assert.equal(a.got("dock.snap").length, 0, "the other AFOS never");
  await vm.runInContext(`markStopped(${rb.tab}, USER_STOP)`, w.ctx);
  assert.ok(await until(() => b.got("stopped").some((e) => e.tab === rb.tab)));
  assert.equal(a.got("stopped").length, 0, "a stop in the Z8 AFOS's tab is not WSL's business");
});

test("the hands of one AFOS never act in a tab the other opened", async () => {
  const { a, b, w } = two();
  await until(() => a.paired && b.paired);
  const o = await a.cmd({ cmd: "open", url: "https://form.example/" });
  assert.equal(o.ok, true);
  const mineRead = await b.cmd({ cmd: "form.read", tab: o.tab });
  assert.equal(mineRead.ok, false); assert.match(mineRead.error, /not an AFOS tab/);
  const listB = await b.cmd({ cmd: "tabs" });
  assert.ok(!listB.tabs.some((t) => t.id === o.tab), "nor lists it");
  const listA = await a.cmd({ cmd: "tabs" });
  assert.ok(listA.tabs.some((t) => t.id === o.tab));
  assert.ok(listA.tabs.some((t) => t.id === 11) && !listA.tabs.some((t) => t.id === 12), "each its own AFOS page");
});

test("one server alone (an extension before the second row): unchanged — the legacy server/token pair is the only link", async () => {
  const a = afos(WSL, "only");
  const w = worker({ local: { server: URL_WSL, token: "only" }, servers: { [URL_WSL]: a } });
  assert.ok(await until(() => a.paired));
  assert.deepEqual(w.opened, [URL_WSL]);
  const r = await a.cmd({ cmd: "dock.show", open: "https://a.example/", ...SLOT, at: { x: 10, y: 10 } });
  assert.equal(r.ok, true);
});

test("removing the second server closes its link and leaves the first paired", async () => {
  const { a, b, w } = two();
  await until(() => a.paired && b.paired);
  const bsock = b.sock;
  w.disk.server2 = ""; w.disk.token2 = "";
  w.fire("storage", { server2: { newValue: "" }, token2: { newValue: "" } }, "local");
  assert.ok(await until(() => bsock.readyState === 3), "the Z8 AFOS's link closed");
  await sleep(50);
  assert.equal(a.sock.readyState, 1, "WSL's stays");
});

// ---- the Z8 browser: viewer mode ----------------------------------------------------------------------------------------------
const NEKO_WIN = [{ id: 1, type: "normal", state: "maximized", left: 0, top: 0, width: 1920, height: 1080 }];
const NEKO_TABS = [{ id: 21, windowId: 1, url: "https://web.whatsapp.com/", active: true, title: "WhatsApp" },
  { id: 22, windowId: 1, url: "https://mail.google.com/", active: false, title: "Gmail" }];
function viewer() {
  const z = afos("http://127.0.0.1:8431", "z8-browser-token", "viewer");
  const url = "ws://127.0.0.1:8431/api/hands?browser=z8";
  const w = worker({ managed: { server: url, token: z.token }, servers: { "ws://127.0.0.1:8431/api/hands": z }, wins: NEKO_WIN, tabs: NEKO_TABS });
  return { z, w, url };
}

test("the Z8 browser pairs from its managed policy, as the browser z8", async () => {
  const { z, w, url } = viewer();
  assert.ok(await until(() => z.paired));
  assert.deepEqual(w.opened, [url], "the address names the browser: ?browser=z8");
});

test("viewer mode: every tab is in the mirror; a button brings its tab to the front, '+' a new tab, × closes — no window is placed", async () => {
  const { z, w } = viewer();
  await until(() => z.paired);
  assert.ok(await until(() => lastMirror(z) && lastMirror(z).windows.length === 1), "the mirror after pairing");
  assert.deepEqual(lastMirror(z).windows[0].tabs.map((t) => t.id), [21, 22]);
  assert.equal(lastMirror(z).current, 1);
  const s = await z.cmd({ cmd: "dock.show", tab: 22 });
  assert.equal(s.ok, true, JSON.stringify(s));
  assert.equal(w.tabs.get(22).active, true);
  const n = await z.cmd({ cmd: "dock.show", open: "" });
  assert.equal(n.ok, true); assert.equal(n.created, true);
  assert.equal(w.tabs.get(n.tab).windowId, 1, "a tab of the one window, never a window of its own");
  assert.equal(w.tabs.get(n.tab).url, "chrome://newtab/");
  const g = await z.cmd({ cmd: "dock.show", open: "https://web.telegram.org/" });
  assert.equal(w.tabs.get(g.tab).url, "https://web.telegram.org/");
  assert.equal(w.calls.filter((c) => c[0] === "windows.create").length, 0);
  assert.equal(w.calls.filter((c) => c[0] === "windows.update" && ("left" in c[2] || "width" in c[2])).length, 0, "no placement");
  assert.equal(w.calls.filter((c) => c[0] === "getZoom").length, 0, "no AFOS tab to measure: none runs in this browser");
  await z.cmd({ cmd: "dock.close", tabs: [21] });
  assert.ok(!w.tabs.has(21));
  assert.equal((await z.cmd({ cmd: "dock.hide" })).ok, true, "dock.hide does nothing: the page pauses its video");
  assert.equal(w.wins.get(1).state, "maximized", "never minimized: the messaging readers need a page that keeps painting");
  assert.ok(await until(() => { const m = lastMirror(z); return m && m.windows[0].tabs.some((t) => t.id === g.tab) && !m.windows[0].tabs.some((t) => t.id === 21); }),
    "the mirror follows");
  const bad = await z.cmd({ cmd: "dock.show", tab: 999 });
  assert.equal(bad.ok, false);
  assert.equal((await z.cmd({ cmd: "dock.show", open: "javascript:alert(1)" })).ok, false);
});

test("viewer mode: the hands may act in every tab of the Z8 browser (all of it is AFOS's), and a tab he opened joins the mirror", async () => {
  const { z, w } = viewer();
  await until(() => z.paired);
  const list = await z.cmd({ cmd: "tabs" });
  assert.deepEqual(list.tabs.map((t) => t.id).sort(), [21, 22]);
  const t = await (async () => { const x = { id: 77, windowId: 1, url: "https://example.org/", active: true, title: "x" }; w.tabs.set(77, x); w.fire("created", { ...x }); return x; })();
  assert.ok(await until(() => lastMirror(z) && lastMirror(z).windows[0].tabs.some((x) => x.id === t.id)));
  const r = await z.cmd({ cmd: "form.read", tab: 77 });
  assert.notEqual(r.error, "not an AFOS tab: the hands act only in tabs opened within AFOS", "a tab of the Z8 browser is the hands' to read");
});

// ---- the options page's second row ------------------------------------------------------------------------------------------
function options(stored = {}) {
  const els = {}, disk = plain(stored), hooks = [];
  const el = (id) => (els[id] ||= { id, value: "", placeholder: "", textContent: "", className: "", listeners: {},
    addEventListener(n, f) { this.listeners[n] = f; } });
  const chrome = { storage: { local: { get: async (keys) => Object.fromEntries([].concat(keys).filter((k) => k in disk).map((k) => [k, plain(disk[k])])),
    set: async (x) => { Object.assign(disk, plain(x)); } }, onChanged: { addListener: (f) => hooks.push(f) } } };
  const ctx = vm.createContext({ chrome, document: { getElementById: el }, console });
  vm.runInContext(readFileSync(join(extDir, "options.js"), "utf-8"), ctx);
  return { el, disk, save: async () => { await els.save.listeners.click(); await sleep(5); } };
}

test("options: a second AFOS on :8433 is saved beside the first; a bad or a duplicate address is refused; empty removes it", async () => {
  const o = options({ server: URL_WSL, token: "t1" });
  await sleep(5);
  assert.equal(o.el("server").value, URL_WSL);
  o.el("server2").value = URL_Z8F; o.el("token2").value = "t2";
  await o.save();
  assert.deepEqual([o.disk.server, o.disk.token, o.disk.server2, o.disk.token2], [URL_WSL, "t1", URL_Z8F, "t2"]);
  assert.equal(o.el("token2").value, "", "the token field is emptied: never shown again");
  o.el("server2").value = "ws://evil.example:8433/api/hands"; await o.save();
  assert.equal(o.disk.server2, URL_Z8F, "only a loopback address");
  assert.match(o.el("state2").textContent, /must be ws:\/\/127\.0\.0\.1/);
  o.el("server2").value = URL_WSL; await o.save();
  assert.equal(o.disk.server2, URL_Z8F, "never the first one twice");
  o.el("server2").value = URL_Z8F; await o.save();
  assert.equal(o.disk.token2, "t2", "saved again without a new token: the stored one stays");
  o.el("server2").value = ""; await o.save();
  assert.deepEqual([o.disk.server2, o.disk.token2], ["", ""], "empty: no second AFOS, its token forgotten");
  o.el("server").value = "ws://127.0.0.1:8433/api/hands?browser=z8"; await o.save();
  assert.equal(o.disk.server, "ws://127.0.0.1:8433/api/hands?browser=z8", "the door's browser query is allowed");
});
