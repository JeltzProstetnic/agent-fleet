// CFG-1328 review round 2, N4: extension/afos-hands/background.js judges a tab it did not open by the tab's address
// (chrome.tabs.get) and only THEN injects — a popup bounced off the AFOS origin can navigate in between, so the page that
// answers is no longer AFOS's. The worker runs here in a node vm with a fake `chrome`: the tab's address says AFOS, the
// page that answers (frame 0) reports the attacker's origin, as a page that moved in the gap would. Deterministic, where
// the real-Chrome race (tests/hands_ext.check.mjs, "N4 popup race") only sometimes lands in the gap.
// node --test prototypes/aos-shell/tests/hands_worker.test.mjs (tests/test_hands_worker_js.py runs it inside pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const ext = join(here, "..", "extension", "afos-hands");
const AFOS = "http://127.0.0.1:8431", EVIL = "http://127.0.0.3:9999", TAB = 7, OPENED = 9;
const IBAN = ["AT00", "SECRET", "IBAN"].join("");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function fakePage(answerFrom, calls, fillMs) {   // what page.js answers in frame 0 — at whatever origin the tab really is by now
  let onStop = null;
  return {
    read: () => { calls.push("read"); return { origin: answerFrom, url: answerFrom + "/evil2", title: "EVIL2", fields: [{ ref: "f0", name: "iban", value: IBAN }] }; },
    take: () => { calls.push("take"); return { ok: true, origin: answerFrom }; },
    fill: () => { calls.push("fill"); return new Promise((res) => {   // a fill takes fillMs, or ends early when the worker stops it
      onStop = (why) => res({ origin: answerFrom, filled: [], kept: [], refused: [], stopped: true, reason: why || "the user took over this tab" });
      setTimeout(() => res({ origin: answerFrom, filled: ["f0"], kept: [], refused: [], stopped: false, landed: { f0: true } }), fillMs);
    }); },
    highlight: () => { calls.push("highlight"); return { ok: true, origin: answerFrom }; },
    release: (o) => { calls.push("release"); if (!(o && o.keepBanner)) calls.bannerUp = false; return { ok: true, origin: answerFrom }; },
    banner: (on) => { calls.push("banner:" + on); calls.bannerUp = !!on; return { ok: true, origin: answerFrom }; },   // "Fleet stopped here — Resume"
    stop: (why) => { calls.push("stop:" + why); if (onStop) onStop(why); return true; },
  };
}

const SOURCE = readFileSync(join(ext, "background.js"), "utf-8"), SHIPPED = /SETTLE_MS = (\d+)/;
function source(settle) {   // the shipped worker; the vm runs shorten its settle window so a test takes ms, not seconds
  if (settle === null) return SOURCE;   // null: as shipped
  assert.equal((SOURCE.match(new RegExp(SHIPPED, "g")) || []).length, 1, "one SETTLE_MS declaration to shorten");
  return SOURCE.replace(SHIPPED, `SETTLE_MS = ${settle}`);
}

function worker(answerFrom, { fillMs = 0, leftover = [], fillThrows = false, fillStops = false, settle = 150 } = {}) {
  const calls = [], files = [], hooks = {}, dnr = [];   // answerFrom: the origin the page reports
  let rules = leftover.map((id) => ({ id }));
  // every listener of an event is called, as Chrome does (the docked browser adds its own to tabs.onRemoved / onCreated)
  const fns = {}, listener = (name) => ({ addListener(f) {
    (fns[name] ||= []).push(f);
    hooks[name] = (...a) => { let r; for (const g of fns[name]) { const x = g(...a); if (x !== undefined) r = x; } return r; };
  } });
  const page = fakePage(answerFrom, calls, fillMs);
  if (fillStops) page.fill = () => {   // the page submits on change: its beforeunload watch tells the worker first, then the fill ends
    const reason = "the page tried to submit — stopped";
    calls.push("fill"); hooks.message({ type: "stopped", reason }, { tab: { id: TAB } });
    return { origin: answerFrom, filled: [], kept: [], refused: [], stopped: true, reason };
  };
  const run = async (o) => {
    if (o.files) { files.push(o.files); return []; }
    if (fillThrows && String(o.func).includes(".fill(")) throw new Error("Frame with ID 0 was removed.");
    return [{ frameId: 0, result: await o.func(...(o.args || [])) }];
  };
  const chrome = {
    tabs: { onCreated: listener("created"), onRemoved: listener("removed"), onUpdated: listener("updated"), query: async () => [],
      onActivated: listener("activated"), onAttached: listener("attached"), onDetached: listener("detached"),   // the docked browser's
      get: async (id) => ({ id, url: AFOS + "/api/frame-probe", status: "complete" }) },   // the address checked: still AFOS
    // the docked websites' windows (CFG-1328 Q-1328-9, CFG-1388, CFG-1399; tests/dock_worker.test.mjs)
    windows: { onRemoved: listener("winRemoved"), onCreated: listener("winCreated"), onBoundsChanged: listener("bounds"), onFocusChanged: listener("focus") },
    storage: { onChanged: listener("storage"), session: { get: async () => ({}), set: async () => {} }, local: { get: async () => ({}), set: async () => {} } },
    runtime: { onStartup: listener("startup"), onInstalled: listener("installed"), onMessage: listener("message"), getURL: (p) => p, id: "x" },
    scripting: { executeScript: run },
    declarativeNetRequest: {
      getSessionRules: async () => rules.map((r) => ({ ...r })),
      updateSessionRules: async (u) => { dnr.push(JSON.parse(JSON.stringify(u)));
        rules = rules.filter((r) => !(u.removeRuleIds || []).includes(r.id)).concat(u.addRules || []); } },
    webRequest: { onErrorOccurred: listener("netError") },
  };
  const sent = [];   // what the worker tells AFOS over its link (events: stopped, resumed)
  const ctx = vm.createContext({ chrome, console, TextEncoder, crypto: globalThis.crypto, setTimeout, clearTimeout, setInterval,
    clearInterval, URL, fetch: async () => { throw new Error("offline"); }, WebSocket: class {}, location: { origin: answerFrom },
    __sent: (s) => sent.push(JSON.parse(s)) });
  ctx.importScripts = (...fs) => { for (const f of fs) vm.runInContext(readFileSync(join(ext, f), "utf-8"), ctx); };   // geom.js, as Chrome loads it
  vm.runInContext(source(settle), ctx);
  const policy = readFileSync(join(ext, "policy.json"), "utf-8");
  vm.runInContext(`bundled = ${policy}; afosOrigins = [${JSON.stringify(AFOS)}]; opened.add(${OPENED});`, ctx);
  ctx[Symbol.for("afos.hands")] = page;
  // the paired link (no real socket here) — set once the worker's own connect() (no token: it drops any ws) has run
  const ready = async () => { await sleep(5); vm.runInContext("if (!ws) ws = { readyState: 1, send: (s) => __sent(s) };", ctx); };
  return { handle: async (m) => { await ready(); return vm.runInContext("handle", ctx)(m); }, ready, calls, files, hooks, dnr,
    rules: () => rules, ctx, sent };
}
// a message from a content script, as chrome.runtime.onMessage delivers it; resolves with the worker's answer
const message = (w, m, sender) => new Promise((res) => { if (w.hooks.message(m, sender, res) !== true) res(undefined); });
const TOP = { tab: { id: TAB }, frameId: 0, url: AFOS + "/api/frame-probe" };   // the stopped tab's top frame
const plain = (x) => JSON.parse(JSON.stringify(x));   // the worker's objects are of the vm's realm
const SEND_STOP = "the page tried to send data while I was filling — stopped", USER_STOP = "the user took over this tab";
const FILL = { cmd: "form.fill", tab: TAB, frame: 0, fields: [{ ref: "f0", value: "x" }] };

test("N3: a fill runs under a session rule for its tab alone — non-GET requests and frame navigations blocked — gone after", async () => {
  const w = worker(AFOS, { fillMs: 50 });
  let during = null;
  const p = w.handle(FILL);
  await sleep(25); during = plain(w.rules());
  const r = await p;
  console.log("rules during the fill:", JSON.stringify(during));
  assert.equal(r.ok, true); assert.equal(r.stopped, false);
  assert.equal(during.length, 3);
  const tabRules = during.filter((x) => JSON.stringify(x.condition.tabIds) === JSON.stringify([TAB]));
  assert.equal(tabRules.length, 2);
  for (const rule of during) assert.equal(rule.action.type, "block");
  assert.ok(tabRules.some((x) => JSON.stringify(x.condition.excludedRequestMethods) === '["get"]' && !x.condition.resourceTypes), "every method but GET");
  assert.ok(tabRules.some((x) => JSON.stringify((x.condition.resourceTypes || []).sort()) === '["main_frame","sub_frame"]'), "every navigation");
  // round 4: the page's own service worker sends with tabId -1 — its non-GET requests are blocked by the tab's origin
  const sw = during.find((x) => JSON.stringify(x.condition.tabIds) === "[-1]");
  assert.ok(sw, "a rule for the tab's service workers");
  assert.deepEqual(sw.condition.initiatorDomains, [new URL(AFOS).hostname]);
  assert.deepEqual(sw.condition.excludedRequestMethods, ["get"]);
  assert.equal(plain(w.rules()).length, 3, "round 5: still there after the fill — until release or his first input");
  await w.handle({ cmd: "release", tab: TAB });
  assert.deepEqual(plain(w.rules()), [], "gone with the release");
});

test("round 4: the shipped settle window is 3 s — a debounced autosave (1.2 s) still meets the rule", () => {
  const w = worker(AFOS, { settle: null });
  assert.equal(vm.runInContext("SETTLE_MS", w.ctx), 3000);
});

test("round 5: the rules outlive the fill on EVERY path — stopped, error, done — until release, no sooner than the settle window", async () => {
  for (const opt of [{ fillStops: true }, { fillThrows: true }, { fillMs: 10 }]) {
    const w = worker(AFOS, { ...opt, settle: 300 });
    const r = await w.handle(FILL);
    await sleep(400);   // longer than the settle window: a late submit (the review's 3.6 s) still meets them
    const kept = plain(w.rules()).length;
    const t0 = Date.now();
    await w.handle({ cmd: "release", tab: TAB });
    console.log(JSON.stringify(opt), "rules after the fill:", kept, "release took", Date.now() - t0, "ms");
    assert.equal(kept, 3, JSON.stringify(opt));
    assert.deepEqual(plain(w.rules()), []);
    if (opt.fillStops || opt.fillThrows) assert.equal(r.stopped, true);
  }
  const w = worker(AFOS, { fillMs: 10, settle: 300 });   // a release right after the fill waits out the settle window first
  await w.handle(FILL);
  const t0 = Date.now();
  await w.handle({ cmd: "release", tab: TAB });
  assert.ok(Date.now() - t0 >= 200, `release lifted the rules after ${Date.now() - t0} ms`);
  assert.deepEqual(plain(w.rules()), []);
});

test("round 5: his input lifts the rules AT ONCE — after stopping a fill in progress — and answers once they are gone", async () => {
  const w = worker(AFOS, { fillMs: 10, settle: 5000 });
  await w.handle(FILL);
  assert.equal(plain(w.rules()).length, 3);
  let answered = null;
  w.hooks.message({ type: "input", at: Date.now() - 60000 }, { tab: { id: TAB } }, (x) => { answered = x; });   // from before the fill
  await sleep(30);
  assert.equal(plain(w.rules()).length, 3, "an input from before the fill lifts nothing");
  const t0 = Date.now();
  const kept = w.hooks.message({ type: "input", at: Date.now() }, { tab: { id: TAB } }, (x) => { answered = x; });
  for (let i = 0; i < 50 && !(answered && answered.lifted); i++) await sleep(5);
  console.log("his click lifted the rules in", Date.now() - t0, "ms:", JSON.stringify(answered));
  assert.equal(kept, true, "the listener answers asynchronously");
  assert.deepEqual(plain(w.rules()), [], "his Send goes out");
  assert.ok(Date.now() - t0 < 1000, "at once, not after the settle window");
  const u = worker(AFOS, { fillMs: 400, settle: 5000 });   // during a fill: the fill stops first, then the rules go
  const p = u.handle(FILL);
  await sleep(50);
  u.hooks.message({ type: "input", at: Date.now() }, { tab: { id: TAB } }, () => {});
  const r = await p;
  assert.equal(r.stopped, true); assert.equal(r.reason, USER_STOP);
  await sleep(20);
  assert.deepEqual(plain(u.rules()), []);
});

test("round 6: the worker records how long his input took to lift the rules (from the event to the rules gone)", async () => {
  const w = worker(AFOS, { fillMs: 10, settle: 5000 });
  await w.handle(FILL);
  assert.equal(vm.runInContext("lastLift", w.ctx), null);
  let answered = null;
  const at = Date.now();
  w.hooks.message({ type: "input", at }, { tab: { id: TAB } }, (x) => { answered = x; });
  for (let i = 0; i < 50 && !answered; i++) await sleep(5);
  const lift = plain(vm.runInContext("lastLift", w.ctx));
  console.log("lift:", JSON.stringify(lift));
  assert.equal(lift.at, at); assert.ok(lift.ms >= 0 && lift.ms < 200, JSON.stringify(lift));
  assert.deepEqual(plain(w.rules()), []);
});

test("round 5: a page's own send after the fill, with no input from him, is still blocked and stops the tab; a closed tab takes its rules along", async () => {
  const w = worker(AFOS, { fillMs: 10, settle: 100 });
  const r = await w.handle(FILL);
  assert.equal(r.stopped, false);
  await sleep(300);   // well past the settle window
  w.hooks.netError({ tabId: TAB, method: "POST", type: "main_frame", error: "net::ERR_BLOCKED_BY_CLIENT" });
  await sleep(20);
  const next = await w.handle(FILL);
  assert.equal(next.ok, false); assert.match(next.error, /send data/);
  assert.equal(plain(w.rules()).length, 3);
  w.hooks.removed(TAB);
  await sleep(20);
  assert.deepEqual(plain(w.rules()), [], "a closed tab leaves no rule behind (the service-worker one would block its origin)");
});

test("round 4: a non-GET request of the tab's own service worker, blocked, stops the fill; another origin's changes nothing", async () => {
  const w = worker(AFOS, { fillMs: 60 });
  const p = w.handle(FILL);
  await sleep(20);
  w.hooks.netError({ tabId: -1, initiator: "http://127.0.0.9:1", method: "POST", error: "net::ERR_BLOCKED_BY_CLIENT" });
  await sleep(10);
  assert.ok(!w.calls.some((c) => c.startsWith("stop:")), "another origin's worker: nothing stopped");
  w.hooks.netError({ tabId: -1, initiator: AFOS, method: "POST", error: "net::ERR_BLOCKED_BY_CLIENT" });
  const r = await p;
  assert.equal(r.stopped, true); assert.equal(r.reason, SEND_STOP);
});

test("N3: a request the rule blocked during the fill stops it, also one that comes just after the last field", async () => {
  for (const at of [20, 120]) {   // mid-fill, and after the page's fill returned but before the worker let go
    const w = worker(AFOS, { fillMs: 60 });
    const p = w.handle(FILL);
    await sleep(at);
    w.hooks.netError({ tabId: TAB, frameId: 0, method: "POST", type: "xmlhttprequest", error: "net::ERR_BLOCKED_BY_CLIENT" });
    const r = await p;
    console.log(`blocked at ${at} ms:`, JSON.stringify(r));
    assert.equal(r.stopped, true); assert.equal(r.reason, SEND_STOP);
    assert.equal(plain(w.rules()).length, 3, "the rules stay: the page is still trying");
    const next = await w.handle(FILL);
    assert.equal(next.ok, false); assert.match(next.error, /send data/);
  }
});

test("N3: another tab's blocked request, or another error, changes nothing", async () => {
  const w = worker(AFOS, { fillMs: 60 });
  const p = w.handle(FILL);
  await sleep(20);
  w.hooks.netError({ tabId: TAB + 1, method: "POST", error: "net::ERR_BLOCKED_BY_CLIENT" });
  w.hooks.netError({ tabId: TAB, method: "POST", error: "net::ERR_CONNECTION_REFUSED" });
  const r = await p;
  assert.equal(r.stopped, false);
});

test("N3: the rule goes with the release when the fill threw (the frame left), and leftovers go when the worker starts", async () => {
  const w = worker(AFOS, { fillThrows: true });
  const r = await w.handle(FILL);
  assert.equal(r.stopped, true);
  await w.handle({ cmd: "release", tab: TAB });
  assert.deepEqual(plain(w.rules()), []);
  const v = worker(AFOS, { leftover: [41, 42] });
  await sleep(30);
  console.log("at start:", JSON.stringify(v.dnr));
  assert.deepEqual(plain(v.rules()), []);
});

test("N2: his input relayed from ANY frame of the tab (a frame no take-over reached) stops a fill in progress", async () => {
  const w = worker(AFOS, { fillMs: 400 });
  const p = w.handle(FILL);
  await sleep(50);
  w.hooks.message({ type: "input", at: Date.now() - 60000 }, { tab: { id: TAB }, frameId: 12 });   // from before the fill: ignored
  w.hooks.message({ type: "input", at: Date.now() }, { tab: { id: TAB + 1 }, frameId: 0 });       // another tab: ignored
  await sleep(30);
  assert.ok(!w.calls.some((c) => c.startsWith("stop:")), "nothing stopped yet");
  w.hooks.message({ type: "input", at: Date.now() }, { tab: { id: TAB }, frameId: 12 });            // a frame inside a closed shadow root
  const r = await p;
  console.log("relayed input:", JSON.stringify(r), w.calls.join(","));
  assert.equal(r.stopped, true); assert.equal(r.reason, USER_STOP);
  assert.ok(w.calls.includes("stop:" + USER_STOP), "the reason goes into the page's stop too");
});

test("N2: every injection carries guard.js before page.js, so a frame loaded before the extension still gets the guard", async () => {
  const w = worker(AFOS);
  await w.handle({ cmd: "form.read", tab: TAB });
  await w.handle({ cmd: "form.fill", tab: TAB, frame: 0, fields: [{ ref: "f0", value: "x" }] });
  console.log("injected files:", JSON.stringify(w.files));
  assert.ok(w.files.length >= 2);
  for (const f of w.files) assert.deepEqual([...f], ["guard.js", "page.js"]);   // spread: the worker's arrays are of the vm's realm
});

test("form.read: a tab whose page answers from another origin yields nothing, not the page's fields", async () => {
  const w = worker(EVIL);
  const r = await w.handle({ cmd: "form.read", tab: TAB });
  console.log("read through the gap:", JSON.stringify(r));
  assert.equal(r.ok, false);
  assert.match(r.error, /not an AFOS tab/);
  assert.ok(!JSON.stringify(r).includes(IBAN), "the attacker page's field values never reach the caller");
});

test("form.fill: the take-over is undone and nothing is filled on a page that moved off AFOS", async () => {
  const w = worker(EVIL);
  const r = await w.handle({ cmd: "form.fill", tab: TAB, frame: 0, fields: [{ ref: "f0", value: "x" }] });
  console.log("fill through the gap:", JSON.stringify(r), w.calls.join(","));
  assert.equal(r.ok, false);
  assert.match(r.error, /not an AFOS tab/);
  assert.ok(!w.calls.includes("fill"), "fill() never ran");
  assert.ok(w.calls.includes("release"), "the bar the take put up is taken down again");
});

test("highlight: refused when frame 0 is no longer at an AFOS origin", async () => {
  const w = worker(EVIL);
  const r = await w.handle({ cmd: "highlight", tab: TAB, ref: "f0" });
  console.log("highlight through the gap:", JSON.stringify(r));
  assert.equal(r.ok, false);
  assert.match(r.error, /not an AFOS tab/);
  assert.ok(!w.calls.includes("highlight"));
});

test("the same tab still at the AFOS origin reads and fills as before (the check is not a blanket refusal)", async () => {
  const w = worker(AFOS);
  const r = await w.handle({ cmd: "form.read", tab: TAB });
  assert.equal(r.ok, true);
  assert.equal(r.frames.length, 1);
  const f = await w.handle({ cmd: "form.fill", tab: TAB, frame: 0, fields: [{ ref: "f0", value: "x" }] });
  console.log("fill at AFOS:", JSON.stringify(f));
  assert.equal(f.ok, true);
  assert.deepEqual(f.filled, ["f0"]);
  assert.equal(f.origin, undefined, "the origin is the worker's business, not the caller's");
});

test("a tab the broker opened may be anywhere (the user's form site): its origin is not judged", async () => {
  const w = worker(EVIL);
  const r = await w.handle({ cmd: "form.read", tab: OPENED });
  assert.equal(r.ok, true);
  const h = await w.handle({ cmd: "highlight", tab: OPENED, ref: "f0" });
  assert.equal(h.ok, true);
});

// ---- Q-1328-11 (the DEV): after the user stops the hands in a tab, only HIS OWN Resume lifts it --------------------------
const BLOCKED = { tabId: TAB, method: "POST", type: "xmlhttprequest", error: "net::ERR_BLOCKED_BY_CLIENT" };
const stopEvents = (w) => w.sent.filter((e) => e.type === "event" && e.event === "stopped" && e.tab === TAB);
async function hisStop(opts = {}) {   // a fill he stops with a key or click of his, mid-fill
  const w = worker(AFOS, { fillMs: 400, settle: 50, ...opts });
  const p = w.handle(FILL);
  await sleep(60);
  w.hooks.message({ type: "input", at: Date.now() }, TOP, () => {});
  const r = await p;
  assert.equal(r.stopped, true); assert.equal(r.reason, USER_STOP);
  await sleep(10);
  return w;
}

test("Q-1328-11: a caller's release never lifts his stop — the stop, the refusal and the page's state stay", async () => {
  const w = await hisStop();
  const calls = w.calls.length;
  const rel = plain(await w.handle({ cmd: "release", tab: TAB }));
  console.log("release after his stop:", JSON.stringify(rel));
  assert.equal(rel.ok, false); assert.equal(rel.stopped, true); assert.equal(rel.user, true); assert.match(rel.error, /Resume/);
  assert.ok(!w.calls.slice(calls).includes("release"), "the page was not told to let go");
  const next = plain(await w.handle(FILL));
  assert.equal(next.ok, false); assert.match(next.error, /Resume/);
  assert.ok(stopEvents(w).some((e) => e.user === true), "AFOS learns that the stop is his");
});

test("Q-1328-11: the banner 'Fleet stopped here — Resume' goes up in the stopped tab, and again when the page reloads", async () => {
  const w = await hisStop();
  assert.ok(w.calls.includes("banner:true"), w.calls.join(","));
  const n = w.calls.filter((c) => c === "banner:true").length;
  w.hooks.updated(TAB, { status: "complete" }, { id: TAB, windowId: 1, url: AFOS + "/api/frame-probe" });   // a reload, a navigation
  await sleep(30);
  assert.equal(w.calls.filter((c) => c === "banner:true").length, n + 1);
  w.hooks.updated(TAB + 1, { status: "complete" }, { id: TAB + 1, windowId: 1, url: AFOS + "/x" });   // another tab: nothing
  await sleep(30);
  assert.equal(w.calls.filter((c) => c === "banner:true").length, n + 1);
});

test("Q-1328-11: a stop the PAGE caused is no decision of his — release ends it; his press in the tab makes it his", async () => {
  const w = worker(AFOS, { fillMs: 10, settle: 80 });
  assert.equal((await w.handle(FILL)).stopped, false);
  w.hooks.netError(BLOCKED);   // the page tried to send after the fill: stopped, not by him
  await sleep(20);
  assert.match(plain(await w.handle(FILL)).error, /send data/);
  assert.equal(plain(await w.handle({ cmd: "release", tab: TAB })).ok, true);
  assert.equal(plain(await w.handle(FILL)).ok, true, "released: the fleet may fill again");
  // the page stops it again, then he presses in that tab: now it is his
  w.hooks.netError(BLOCKED);
  await sleep(20);
  w.hooks.message({ type: "input", at: Date.now() }, TOP, () => {});
  await sleep(20);
  const rel = plain(await w.handle({ cmd: "release", tab: TAB }));
  assert.equal(rel.ok, false); assert.equal(rel.user, true);
  assert.ok(stopEvents(w).some((e) => e.user === true && /send data/.test(e.reason)), JSON.stringify(stopEvents(w)));
});

test("Q-1328-11: his press while a release waits out the settle window keeps the stop — his", async () => {
  const w = worker(AFOS, { fillMs: 10, settle: 300 });
  await w.handle(FILL);
  w.hooks.netError(BLOCKED);
  await sleep(20);
  const p = w.handle({ cmd: "release", tab: TAB });
  await sleep(120);
  w.hooks.message({ type: "input", at: Date.now() }, TOP, () => {});
  const rel = plain(await p);
  console.log("release raced by his press:", JSON.stringify(rel));
  assert.equal(rel.ok, false); assert.equal(rel.user, true);
  assert.equal(plain(await w.handle(FILL)).ok, false);
  assert.equal(w.calls.bannerUp, true, "review LOW 4: the banner is still up (his stop), not taken down by the release");
});

test("review LOW 4: a release that ends a page stop takes the banner down only once the stop is lifted", async () => {
  const w = worker(AFOS, { fillMs: 10, settle: 200 });
  await w.handle(FILL);
  w.hooks.netError(BLOCKED);
  await sleep(20);
  assert.equal(w.calls.bannerUp, true, "a page stop shows the banner too");
  const p = w.handle({ cmd: "release", tab: TAB });
  await sleep(80);
  assert.equal(w.calls.bannerUp, true, "during the settle wait the tab is still stopped: the banner stays");
  assert.equal(plain(await p).ok, true);
  assert.equal(w.calls.bannerUp, false, "lifted: the banner goes");
});

test("Q-1328-11: the page's banner Resume needs his own press in that tab's top frame, after the stop", async () => {
  const w = await hisStop();
  let a = plain(await message(w, { type: "resume" }, TOP));   // no press of his since the stop: a content-script message alone
  assert.equal(a.ok, false, JSON.stringify(a));
  w.hooks.message({ type: "input", at: Date.now() }, { tab: { id: TAB }, frameId: 3, url: EVIL + "/f" }, () => {});
  a = plain(await message(w, { type: "resume" }, { tab: { id: TAB }, frameId: 3, url: EVIL + "/f" }));   // a sub-frame's
  assert.equal(a.ok, false, JSON.stringify(a));
  assert.equal(plain(await w.handle(FILL)).ok, false, "still stopped");
  w.hooks.message({ type: "input", at: Date.now() }, TOP, () => {});   // his press on the banner's Resume
  a = plain(await message(w, { type: "resume" }, TOP));
  console.log("banner resume:", JSON.stringify(a));
  assert.equal(a.ok, true, JSON.stringify(a));
  assert.ok(w.sent.some((e) => e.type === "event" && e.event === "resumed" && e.tab === TAB), "AFOS is told");
  assert.ok(w.calls.includes("banner:false") || w.calls.lastIndexOf("release") > w.calls.indexOf("banner:true"), "the banner goes");
  assert.equal(plain(await w.handle(FILL)).ok, true, "the fleet may fill again");
  a = plain(await message(w, { type: "resume" }, TOP));   // one press, one Resume: nothing stopped now
  assert.equal(a.ok, false);
});

const AFOS_PAGE = { tab: { id: 11, url: AFOS + "/" }, frameId: 0, url: AFOS + "/" };   // the AFOS page itself, its top frame
test("Q-1328-11: the broker's resume (his click in AFOS) lifts the stop, the banner and the page's stop state", async () => {
  const w = await hisStop();
  w.hooks.message({ type: "input", at: Date.now(), resume: TAB }, AFOS_PAGE, () => {});   // guard.js: his press on that Resume
  const r = plain(await w.handle({ cmd: "resume", tab: TAB }));
  assert.equal(r.ok, true, JSON.stringify(r));
  assert.ok(w.calls.lastIndexOf("release") > w.calls.indexOf("banner:true"), w.calls.join(","));
  assert.equal(plain(await w.handle(FILL)).ok, true);
  assert.ok(!w.sent.some((e) => e.event === "resumed"), "the broker logs this one from the answer, not twice");
});

// ---- adversarial review of Q-1328-11 (2026-12-08): a caller holding the token, a page in a docked tab --------------------
test("review F1/F4: a resume the server let through (a local caller can fake the Origin header) needs HIS press on that tab's Resume in the AFOS page itself", async () => {
  const w = await hisStop();
  const resume = async () => plain(await w.handle({ cmd: "resume", tab: TAB }));
  let r = await resume();   // POST /api/hands/resume with a faked AFOS Origin: no press of his anywhere
  console.log("forged resume:", JSON.stringify(r));
  assert.equal(r.ok, false); assert.match(r.error, /press/);
  const stopAt = vm.runInContext(`stopAt.get(${TAB})`, w.ctx);
  for (const [why, m, sender] of [
    ["a site's own element marked data-afos-resume", { resume: TAB }, { tab: { id: 12, url: EVIL + "/" }, frameId: 0, url: EVIL + "/" }],
    ["a frame inside the AFOS page", { resume: TAB }, { tab: { id: 11, url: AFOS + "/" }, frameId: 4, url: AFOS + "/" }],
    ["another page at the AFOS origin (an uploaded SVG)", { resume: TAB }, { tab: { id: 13, url: AFOS + "/api/logo/upload" }, frameId: 0, url: AFOS + "/api/logo/upload" }],
    ["his press on another tab's Resume", { resume: TAB + 1 }, AFOS_PAGE],
    ["his press from before the stop", { resume: TAB, at: stopAt - 1 }, AFOS_PAGE],
    ["a press that is no Resume at all", {}, AFOS_PAGE]]) {
    w.hooks.message({ type: "input", at: Date.now(), ...m }, sender, () => {});
    r = await resume();
    assert.equal(r.ok, false, why);
  }
  assert.equal(plain(await w.handle(FILL)).ok, false, "still stopped");
  w.hooks.message({ type: "input", at: Date.now(), resume: TAB }, { ...AFOS_PAGE, url: AFOS + "/index.html" }, () => {});
  assert.equal((await resume()).ok, true, "his press on that Resume in the AFOS page");
  assert.equal(plain(await w.handle(FILL)).ok, true);
  assert.equal((await resume()).ok, false, "one press, one resume");
});

test("review F2: a page stop timed to land just before his own stop report cannot mask his Esc — the stop is his", async () => {
  for (const signal of ["page.js's report", "the guard's relay"]) {
    const w = worker(AFOS, { fillMs: 400, settle: 50 });
    const p = w.handle(FILL);
    await sleep(60);
    const esc = Date.now();
    await sleep(5);
    w.hooks.netError(BLOCKED);   // the page sends on his keydown: the worker hears the blocked request first
    await sleep(20);
    if (signal === "page.js's report") w.hooks.message({ type: "stopped", reason: USER_STOP }, TOP);   // his key stopped it in the page
    else w.hooks.message({ type: "input", at: esc }, TOP, () => {});   // the relay of that key: from before the page's stop
    await p;
    await sleep(20);
    const rel = plain(await w.handle({ cmd: "release", tab: TAB }));
    console.log(signal, "→ release:", JSON.stringify(rel));
    assert.equal(rel.ok, false, signal); assert.equal(rel.user, true, signal);
  }
  const w = worker(AFOS, { fillMs: 10, settle: 50 });   // a press of his from before the fill does not make a later page stop his
  w.hooks.message({ type: "input", at: Date.now() }, TOP, () => {});
  await sleep(10);
  await w.handle(FILL);
  w.hooks.netError(BLOCKED);
  await sleep(20);
  assert.equal(plain(await w.handle({ cmd: "release", tab: TAB })).ok, true);
});
