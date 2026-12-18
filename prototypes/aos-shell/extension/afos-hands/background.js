// AFOS hands (CFG-1328 slice 1), the service worker: one authenticated WebSocket to the AFOS server's /api/hands, and the
// commands it carries, run in the page with chrome.scripting (page.js, no reload). Which tabs (review 2026-12-07,
// finding 2): a tab whose CURRENT address is at one of the exact AFOS origins the server pushed (its Website widgets' frames
// live there; a tab that left that origin is no AFOS tab any more), a tab the broker's `open` created, and a tab such a
// broker-opened tab opened — nothing else, and no port range. Pairing: the token from the options page is never sent; both
// sides prove it by HMAC over the other's nonce, so a stranger server is refused as firmly as a stranger extension. No
// externally_connectable, no page postMessage listener: web pages have no way in. Secret fields and never-stored sites:
// policy.json, applied in page.js and again in the broker. The user's Esc, key or click (guard.js, document_start) stops
// the tab, and — Q-1328-11, the DEV — only the user's OWN Resume lifts that stop: the banner "Fleet stopped here — Resume" this worker
// puts into the stopped page (page.js, a closed shadow root; his trusted press, relayed by guard.js), or the red mark on
// the tab's button in AFOS (the server's `resume`). A stop is his from his first press in the tab on, whatever reason came
// first; the broker's `release` still ends a stop the PAGE caused. Stops are kept in chrome.storage.local — an extension reload
// keeps them (CFG-1388) — and re-sent when the link comes back (finding 6). Docked websites (CFG-1328 Q-1328-9, below): a docked
// Chrome window per AFOS website tab (CFG-1401 part 2), pseudo-maximized within AFOS on his maximize (CFG-1409).
const DEFAULT_SERVER = "ws://127.0.0.1:8431/api/hands";
const KEEPALIVE_MS = 20000;
// his new-tab page (a blank website): Edge's own in Edge, where corporate devices may have no Chrome (CFG-1444) — Edge says "Edg/"
const NEWTAB = typeof navigator !== "undefined" && /\bEdg\//.test(navigator.userAgent || "") ? "edge://newtab/" : "chrome://newtab/";
const USER_STOP = "the user took over this tab", LEFT = "the page navigated away during the fill — stopped";
const SEND_STOP = "the page tried to send data while I was filling — stopped";
const SETTLE_MS = 3000;   // round 4: longer than a usual debounced autosave (the review's 1.2 s went out at 500 ms)
const opened = new Set(), stopped = new Map();   // broker-opened tabs (and their children); tab → why it stopped
// Q-1328-11: the stopped tabs that are his (only his Resume lifts them); when each stop began; his last trusted press in each
// tab's top frame (guard.js relays it) — a banner Resume counts only with a press of his there after the stop, this recent
const mine = new Set(), stopAt = new Map(), lastPress = new Map(), takeAt = new Map();   // takeAt: when the tab's take-over began
const RESUME_MS = 3000, PRESS_WAIT_MS = 400;   // the press may trail the resume message by the guard's relay throttle (200 ms)
// review F1/F4 (2026-12-08): a resume the server lets through needs his press on THAT tab's Resume in the AFOS page itself —
// guard.js relays a trusted press on an element marked data-afos-resume; counted only from the top frame of the AFOS page
// (an AFOS origin, path / — not another page the AFOS origin serves), after the stop, at most RESUME_MS ago, once
let afosIntent = null;
const afosPage = (url) => { try { const u = new URL(url); return isAfosUrl(url) && (u.pathname === "/" || u.pathname === "/index.html"); } catch { return false; } };
const RESUME_ONLY = "stopped by the user: only his own Resume (in AFOS or on the page) lifts it";
importScripts("geom.js");   // DockGeom: where the docked browser goes (pure; tests/dock_geom.test.mjs)
let dockWin = null;   // the docked window AFOS shows, or showed last (CFG-1328); since CFG-1401 part 2 one per AFOS website tab (docks)
// ws: the PAIRED link — the only socket the worker's own events (dock.tabs, stopped, resumed, dock.snap) go out on; attempt: the
// current connect()'s socket, paired or still in its handshake (CFG-1401 part 2, below)
let ws = null, attempt = null, bundled = null, pushed = null, afosOrigins = [], generation = 0, backoff = 1000, retry = null, keep = null;

const enc = new TextEncoder();
const hex = (bytes) => [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
async function hmacHex(token, text) {
  const key = await crypto.subtle.importKey("raw", enc.encode(token), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(new Uint8Array(await crypto.subtle.sign("HMAC", key, enc.encode(text))));
}
const setState = (state, detail = "") => chrome.storage.local.set({ state: { state, detail, at: Date.now() } });
async function loadBundled() {
  if (!bundled) bundled = await (await fetch(chrome.runtime.getURL("policy.json"))).json();
  return bundled;
}
function policy() {
  const never = new Set([...(bundled.never_stored || []), ...((pushed && pushed.never_stored) || [])]);
  return { ...bundled, never_stored: [...never] };
}

// ---- which tabs are AFOS's, and which the user stopped ----------------------------------------------------------------------
// CFG-1388 (the DEV reloaded the extension: "the refresh uncoupled the chrome windows somehow. they are still here but seem not to be
// linked to afos anymore"): chrome.storage.session is cleared by a reload, so they are kept in chrome.storage.local, each with
// its tab's address. A worker restart within the same extension life (storage.session's `live`) takes them as they are; after a
// reload or a browser restart an id counts again only where that tab still shows the address it had — tab ids start over in a
// new browser session, and a bare id is never trusted.
const urlOf = (t) => (t && (t.url || t.pendingUrl)) || "";
async function save() {
  const all = await chrome.tabs.query({});
  const ids = new Set([...opened, ...stopped.keys()]);
  return chrome.storage.local.set({ held: { opened: [...opened], stopped: [...stopped], mine: [...mine],
    urls: all.filter((t) => ids.has(t.id)).map((t) => [t.id, urlOf(t)]) } });
}
let saveT = null;
const saveSoon = () => { clearTimeout(saveT); saveT = setTimeout(() => save().catch(() => {}), 300); };   // a navigation in a kept tab
async function load() {
  const [s, l] = await Promise.all([chrome.storage.session.get("live"), chrome.storage.local.get(["held", "dock", "relinkMs"])]);
  const same = s.live === true, h = l.held || {}, urls = new Map(Array.isArray(h.urls) ? h.urls : []);
  await relinkDock(l.dock, l.relinkMs);   // the docked window first: its tabs are AFOS's whatever their ids were
  const keep = async (id) => Number.isInteger(id) && (same || (urls.has(id) &&
    await chrome.tabs.get(id).then((t) => urlOf(t) === urls.get(id), () => false)));
  for (const id of h.opened || []) if (await keep(id)) opened.add(id);
  for (const [id, why] of h.stopped || []) if (await keep(id)) { stopped.set(id, why); stopAt.set(id, Date.now()); if (why === USER_STOP) mine.add(id); }
  for (const id of h.mine || []) if (stopped.has(id)) mine.add(id);
  if (!same) { await chrome.storage.session.set({ live: true }); await save(); }
}
const originOf = (url) => { try { return new URL(url).origin; } catch { return ""; } };
const isAfosUrl = (url) => !!url && afosOrigins.includes(originOf(url));
const allowed = (tab) => opened.has(tab.id) || isAfosUrl(tab.url);
chrome.tabs.onCreated.addListener((t) => { if (t.openerTabId !== undefined && opened.has(t.openerTabId)) { opened.add(t.id); save(); } });
chrome.tabs.onRemoved.addListener((id) => {   // no rule outlives its tab
  const kept = opened.delete(id) || stopped.has(id);
  forget(id); unblock(id);
  if (kept) save();
});
chrome.tabs.onUpdated.addListener((id, info) => { if (info.url && (opened.has(id) || stopped.has(id))) saveSoon(); });
function forget(id) { stopped.delete(id); mine.delete(id); stopAt.delete(id); lastPress.delete(id); takeAt.delete(id); }
// a stopped tab that loads a page (a reload, a navigation, his own Send) shows the banner again: the stop is still there
chrome.tabs.onUpdated.addListener((id, info) => { if (info.status === "complete" && stopped.has(id)) banner(id, true); });

// ---- the link to AFOS -------------------------------------------------------------------------------------------------
// CFG-1401 part 2 (the live fault of 2026-12-10, afos-hands 0.10: his "+" › Website gave a window AFOS placed and owned, while the
// server's mirror stayed empty — no website button, and AFOS hid the window at once; after his extension reload the hands log read
// unpaired → paired → pairing refused). Two causes, both here: (1) connect() runs twice at once at an install, a reload or a
// browser start (Chrome's onInstalled / onStartup beside the worker's own start; the token saved while it connects), and a run
// that another one had already overtaken still opened its socket after its reads came back — when its reads came back LAST, the
// socket the events went out on was that one, which never pairs, while the other paired and carried AFOS's commands: every
// dock.tabs from then on went nowhere. Now a run that another one started after stops at its next step and opens nothing, and
// onInstalled / onStartup no longer connect at all (the worker's own start does). (2) The events went out on a socket from the
// moment it was made, also while it was still in its handshake, where the server reads the next message as the pairing's answer
// and refuses it (a docked window found again after a reload or a restart is told 50 ms later). Now they go out only on the
// paired link (ws); until then they wait — the pairing itself sends the stops and the docked windows' tabs as they are.
async function connect() {
  clearTimeout(retry); retry = null;
  clearInterval(keep); keep = null;
  const gen = ++generation;
  ws = null;
  if (attempt) { try { attempt.close(1000, "reconnecting"); } catch {} attempt = null; }
  const cfg = await chrome.storage.local.get(["server", "token"]);
  if (gen !== generation) return;   // another connect() began meanwhile: only the newest opens a socket
  if (!cfg.token) { setState("unpaired", "paste the pairing token in the options page"); return; }
  await loadBundled();
  if (gen !== generation) return;
  let sock;
  try { sock = new WebSocket(cfg.server || DEFAULT_SERVER); } catch (e) { setState("disconnected", String(e.message || e)); schedule(gen); return; }
  attempt = sock;
  const nonce = hex(crypto.getRandomValues(new Uint8Array(16)));
  let stage = "hello";
  // CFG-1443: the hello says which afos-hands this is (its manifest's version), so AFOS can say when it is older than ships
  sock.onopen = () => {
    if (gen !== generation) return;
    sock.send(JSON.stringify({ type: "hello", nonce, v: 1, version: chrome.runtime.getManifest().version })); setState("pairing");
  };
  sock.onmessage = async (e) => {
    if (gen !== generation) return;
    let m; try { m = JSON.parse(e.data); } catch { return; }
    if (stage === "hello") {   // after each await: still the newest connect()'s socket, or it says and sends nothing
      const proven = m.type === "welcome" && typeof m.nonce === "string" && m.proof === await hmacHex(cfg.token, "server:" + nonce);
      if (gen !== generation) return;
      if (!proven) {
        stage = "dead"; setState("refused", "the server could not prove the pairing token"); sock.close(4401, "pairing token mismatch"); return;
      }
      const proof = await hmacHex(cfg.token, "client:" + m.nonce);
      if (gen !== generation) return;
      stage = "auth"; sock.send(JSON.stringify({ type: "auth", proof })); return;
    }
    if (stage === "auth") {
      if (m.type !== "ready") return;
      pushed = m.policy || {}; afosOrigins = Array.isArray(pushed.afos_origins) ? pushed.afos_origins : []; stage = "ready"; backoff = 1000;
      ws = sock;   // paired: from now on the worker's events go out here
      for (const [tab, reason] of stopped) tell("stopped", { tab, reason, user: mine.has(tab) });   // what stopped stays stopped
      setState("connected");
      relinkSoon();   // a docked window the browser restored meanwhile (CFG-1388)
      pushTabs();   // the docked browser's tabs as they are now: AFOS starts with no buttons of windows he closed meanwhile
      keep = setInterval(() => { if (sock.readyState === 1) sock.send(JSON.stringify({ type: "ping" })); }, KEEPALIVE_MS);
      return;
    }
    if (stage === "ready" && m.id !== undefined) {
      const r = await handle(m).catch((err) => ({ ok: false, error: String((err && err.message) || err).slice(0, 300) }));
      if (sock.readyState === 1) sock.send(JSON.stringify({ id: m.id, ...r }));
    }
  };
  sock.onclose = (e) => {
    if (gen !== generation) return;
    clearInterval(keep); keep = null; ws = null; attempt = null;
    if (e.code === 4401) setState("refused", "the server refused the pairing token");
    else if (e.code === 4409) setState("replaced", "another copy of this extension paired");
    else if (stage !== "dead") setState("disconnected", `code ${e.code}`);
    schedule(gen);
  };
  sock.onerror = () => {};
}
function schedule(gen) {
  if (gen !== generation) return;
  retry = setTimeout(connect, backoff);
  backoff = Math.min(backoff * 2, 60000);
}
chrome.storage.onChanged.addListener((changes, area) => { if (area === "local" && (changes.server || changes.token)) connect(); });
// a browser start, an install and a reload start the worker, and its own start connects (below), after what it kept is taken up;
// these two listeners are only there so Chrome starts it then — CFG-1401 part 2: each connecting again made two connects at once
chrome.runtime.onStartup.addListener(() => {});
chrome.runtime.onInstalled.addListener(() => {});
const boot = load().catch(() => {});   // what the worker kept; events that need it wait for it
boot.then(clearRules).then(connect);

// ---- the send block (review rounds 3–5) ---------------------------------------------------------------------------------
// N3: from a fill's start the tab sends nothing and navigates nowhere — declarativeNetRequest session rules for that tab id
// block every request but GET and every main_frame / sub_frame navigation; another blocks non-GET requests of service
// workers (tabId -1) whose initiator is one of the tab's origins. A request they blocked stops the take-over. They stay
// after the fill (a submit or a debounced save it set off, a page's own late submit — rounds 4, 5) until his first trusted
// input in any frame of the tab lifts them AT ONCE (after stopping a fill in progress: his click is his turn, his Send must
// go out), or the fleet releases the tab (no sooner than SETTLE_MS after the last fill ended), or the tab closes. N2: that
// relayed input also stops a fill in progress whichever frame got it (one in a closed shadow root, one that navigated).
const blocks = new Map();   // tab → { since, ids, origins, filling, ended }
let nextRule = 1;
const REPORT_MS = Math.min(500, SETTLE_MS);   // what the last field set off still answers with the fill
const originsOf = (res) => [...new Set((res || []).map((r) => r && r.result && r.result.origin).filter((o) => typeof o === "string" && /^https?:/.test(o)))];
const rule = (id, condition) => ({ id, priority: 1, action: { type: "block" }, condition });
async function block(tabId, origins) {   // the tab's rules: made at its first fill, widened when a fill reaches a new origin
  let b = blocks.get(tabId);
  const rules = [];
  if (!b) {
    b = { since: Date.now(), ids: [nextRule++, nextRule++], origins: [], filling: false, ended: 0 };
    blocks.set(tabId, b);
    rules.push(rule(b.ids[0], { tabIds: [tabId], excludedRequestMethods: ["get"] }),
      rule(b.ids[1], { tabIds: [tabId], resourceTypes: ["main_frame", "sub_frame"] }));
  }
  const fresh = origins.filter((o) => !b.origins.includes(o));
  if (fresh.length) {   // the page's own service worker sends on its behalf with tabId -1
    const id = nextRule++;
    b.origins.push(...fresh); b.ids.push(id);
    rules.push(rule(id, { tabIds: [-1], initiatorDomains: [...new Set(fresh.map((o) => new URL(o).hostname))], excludedRequestMethods: ["get"] }));
  }
  if (rules.length) await chrome.declarativeNetRequest.updateSessionRules({ addRules: rules });
  return b;
}
let lastLift = null;   // the last lift his input caused: { at: his event's time, ms: until the rules were gone } — round 6
async function unblock(tabId, at) {   // the rules go; the guard in every frame stops holding his first Enter
  const b = blocks.get(tabId);
  if (!b) return false;
  blocks.delete(tabId);
  try { await chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: b.ids }); } catch {}
  if (at) lastLift = { at, ms: Date.now() - at };
  try {
    await chrome.scripting.executeScript({ target: { tabId, allFrames: true },
      func: () => { const c = globalThis[Symbol.for("afos.hands.core")]; if (c) c.held = false; } });
  } catch {}
  return true;
}
async function heard(tabId, at) {   // his trusted input, relayed from any frame of the tab
  // Q-1328-11: his press in a tab the page had stopped makes the stop his (the page's reason stands): no release lifts it now.
  // Review F2: any press of his since the take-over began counts — a page stop timed to land just after his Esc, before the
  // worker heard of the Esc, must not turn his stop into the page's
  const since = takeAt.has(tabId) ? takeAt.get(tabId) : (stopAt.get(tabId) || 0);
  if (stopped.has(tabId) && !mine.has(tabId) && Number(at) >= since) await markStopped(tabId, USER_STOP, true);
  const b = blocks.get(tabId);
  if (!b || !(Number(at) >= b.since)) return false;
  if (b.filling) await markStopped(tabId, USER_STOP);
  return unblock(tabId, Number(at));
}
async function clearRules() {   // a worker that starts has no fill running: no rule may outlive the one that set it
  try {
    const ids = (await chrome.declarativeNetRequest.getSessionRules()).map((r) => r.id);
    if (ids.length) await chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: ids });
  } catch {}
}
chrome.webRequest.onErrorOccurred.addListener((d) => {
  if (d.error !== "net::ERR_BLOCKED_BY_CLIENT") return;
  if (blocks.has(d.tabId)) return markStopped(d.tabId, SEND_STOP);
  if (d.tabId === -1) for (const [tab, b] of blocks) if (b.origins.includes(d.initiator)) markStopped(tab, SEND_STOP);
}, { urls: ["<all_urls>"] });

// ---- commands ----------------------------------------------------------------------------------------------------------
async function handle(m) {
  switch (m.cmd) {
    case "tabs": return { ok: true, tabs: await listTabs() };
    case "open": return openTab(m.url);
    case "form.read": return withTab(m.tab, readForm);
    case "form.fill": return withTab(m.tab, (tab) => fillForm(tab, m));
    case "highlight": return withTab(m.tab, (tab) => highlight(tab, m));
    case "release": return withTab(m.tab, releaseTab);
    case "resume": return afosResume(m.tab);   // his click on the stopped tab's Resume in AFOS (POST /api/hands/resume)
    case "dock.show": case "dock.go": case "dock.hide": case "dock.close": case "dock.mark": case "dock.unmark": return dockOp(m);
    case "dock.away": return { ok: true, away: await afosAway() };   // CFG-1409 reopened: read only, so not in the dock queue
    default: return { ok: false, error: "unknown command" };
  }
}

// ---- the docked browser (CFG-1328, the DEV Q-1328-9; fix round 2026-12-07; CFG-1401 part 2) ------------------------------
// Normal Chrome windows — tab strip, address bar, bookmarks bar — placed exactly over the AFOS chat's slot. Since CFG-1401
// part 2 (the DEV Q-1401-WINDOWS "One window per AFOS tab"; his words: "the plus website in the top row of the coordinator menu
// should open a new tab, not merge websites into the same chrome pseudo tab. the favorites also. chrome has its own control
// for sub-tabs") every website AFOS opens is a window of its own — one AFOS tab each — and its tab strip holds what that site
// opened itself. AFOS shows one at a time (dockWin); the one shown before steps aside: hidden by AFOS's Windows helper
// (CFG-1389: the server says minimize: false) or else minimized. Where: from Chrome's own zoom of the AFOS tab and its
// window's bounds (geom.js); the page sends CSS pixels only, and every placement answers with the numbers (AFOS logs them).
// A new window opens on Windows on dock.html first, whose title is the server's one-time marker, so the owner helper can find
// it; dock.go then loads the site. A show that finds its window gone says gone — he closed it, it never comes back. Every
// change of their tabs goes to AFOS as dock.tabs (the chat's website buttons); every tab in them counts as AFOS-opened.
const DOCK_MARK = /^AFOS dock [0-9a-f]{12}$/, HTTP = /^https?:\/\/\S+$/, TABS_MAX = 20;
let dockQ = Promise.resolve(), pushT = null;
// every docked window: id → { seen: its tabs as [id, address] (the kept link follows them, CFG-1388), max: pseudo-maximized
// (CFG-1409), relinked: found again after a browser restart, not yet told to AFOS — was: the id it had then (CFG-1449);
// CFG-1449 (several on the screen at once, each on its own slot): what AFOS wants of it — want: shown or hidden — where it goes
// (target: its slot; area: AFOS's area between its bars, CFG-1409), where AFOS's own last placement left it as Chrome read it
// back (placed: AFOS's own moves end exactly there, so a window somewhere else was moved by someone else — CFG-1399), and its
// watch (snapAt: when it was put back lately; snapOff: let be, something keeps moving it) }
const docks = new Map();
const dockEntry = (o = {}) => ({ seen: [], max: false, relinked: false, want: "hidden", target: null, area: null, placed: null, snapAt: [], snapOff: false, ...o });
// the windows of the kept record not found yet after a restart (each until RELINK_MS — a test copy shortens it: relinkMs), the marker tab
let dockPend = [], markTab = null, markPrev = null;
// the worker's events to AFOS: only on the paired link (ws — CFG-1401 part 2: never a socket still in its handshake); false: not sent
const tell = (name, body) => { if (!ws || ws.readyState !== 1) return false; ws.send(JSON.stringify({ type: "event", event: name, ...body })); return true; };
const okGeo = (m) => DockGeom.rect(m.slot) && !!m.inner && m.inner.width > 0 && m.inner.height > 0 &&
  Number.isFinite(m.inner.width) && Number.isFinite(m.inner.height) && (m.area === undefined || DockGeom.rect(m.area));
function dockOp(m) {   // one at a time: two quick opens make two windows, never a third
  const run = () => ({ "dock.show": dockShow, "dock.go": dockGo, "dock.hide": dockHide, "dock.close": dockClose, "dock.mark": dockMark,
    "dock.unmark": dockUnmark, "dock.snap": dockSnap })[m.cmd](m);
  const next = dockQ.then(run, run);
  dockQ = next.catch(() => {});
  return next;
}
async function theWin(id = dockWin) {   // a docked window as Chrome has it now, or null (closed meanwhile: forgotten)
  if (id === null || !docks.has(id)) return null;
  try { return await chrome.windows.get(id); } catch { undock(id); await writeDock(); return null; }
}
function undock(id) { docks.delete(id); if (dockWin === id) dockWin = null; }

// ---- the link kept across an extension reload (CFG-1388) ------------------------------------------------------------------
// chrome.storage.local "dock": the docked windows — each its id, its tabs in order as [id, address], whether it is
// pseudo-maximized — which one AFOS shows, what AFOS wants of it, where AFOS put it. Taken up again at every worker start, each
// window only after checking: the window with that id is there and still holds one of its tabs under the same id and address
// (an extension reload: ids stay), or else — a browser restart gives new ids — the ONE normal window not yet taken whose tabs
// carry exactly those addresses in that order; that one is told to AFOS as relinked (a new Windows handle: AFOS makes itself its
// owner again). None, or two: that window is not linked. A window the browser restores after the worker started is looked for
// as windows and tabs appear, for RELINK_MS. The 0.9 record (one window: {win, tabs, …}) is taken up as one docked window.
let RELINK_MS = 120000;
const RELINK_WAIT_MS = 400;
let relinkT = null, pendT = null;
const boxOf = (o) => (DockGeom.rect(o) ? DockGeom.box(o) : null);
// CFG-1449: each window's own want, slot, area and placement; the top-level fields are the one AFOS showed last (0.12 read those)
function dockRecord() {
  const wins = [...[...docks].map(([win, d]) => ({ win, tabs: d.seen, ...(d.max ? { max: true } : {}), ...(win === dockWin ? { cur: true } : {}),
    want: d.want, target: d.target, area: d.area, placed: d.placed })),
    ...dockPend.map((p) => p.w)];   // a window still awaited after a restart stays in the record
  const cur = dockWin !== null && docks.get(dockWin);
  return wins.length ? { wins, want: cur ? cur.want : "hidden", target: cur ? cur.target : null, area: cur ? cur.area : null, placed: cur ? cur.placed : null } : null;
}
let dockWritten = "", holdT = null;
function writeDock() {   // only what changed is written; not while a quitting browser reports its windows closed (FORGET_MS)
  if (holdT) return Promise.resolve();
  const rec = dockRecord(), s = JSON.stringify(rec);
  if (s === dockWritten) return Promise.resolve();
  dockWritten = s;
  return chrome.storage.local.set({ dock: rec });
}
async function findDock(rec) {   // rec: one kept window {win, tabs}; never one already docked
  const pairs = rec.tabs, want = pairs.map((p) => p[1]).join("\n");
  const w = await chrome.windows.get(rec.win, { populate: true }).catch(() => null);
  if (w && w.type === "normal" && !docks.has(w.id) && (w.tabs || []).some((t) => pairs.some(([id, u]) => id === t.id && u === urlOf(t)))) return { w, moved: false };
  const hits = (await chrome.windows.getAll({ populate: true, windowTypes: ["normal"] }))
    .filter((x) => !docks.has(x.id) && (x.tabs || []).length === pairs.length && x.tabs.map(urlOf).join("\n") === want);
  return hits.length === 1 ? { w: hits[0], moved: true } : null;
}
function takeDock(w, moved, rec) {
  dockPend = dockPend.filter((p) => p.w !== rec);
  docks.set(w.id, dockEntry({ seen: (w.tabs || []).map((t) => [t.id, urlOf(t)]), max: rec.max === true, relinked: moved,
    ...(moved ? { was: rec.win } : {}), want: rec.want === "shown" ? "shown" : "hidden", target: boxOf(rec.target), area: boxOf(rec.area),
    placed: boxOf(rec.placed) }));
  if (rec.cur === true) dockWin = w.id;
  for (const t of w.tabs || []) opened.add(t.id);
  save(); writeDock(); pushTabs();
}
const okPairs = (t) => Array.isArray(t) && t.length > 0 && t.every((p) => Array.isArray(p) && Number.isInteger(p[0]) && typeof p[1] === "string");
async function relinkDock(rec, relinkMs) {
  if (Number.isFinite(relinkMs) && relinkMs >= 500 && relinkMs <= 600000) RELINK_MS = relinkMs;   // a test copy's shorter wait
  if (!rec) return;
  const wins = Array.isArray(rec.wins) ? rec.wins : Number.isInteger(rec.win) ? [{ win: rec.win, tabs: rec.tabs, cur: true }] : [];   // the 0.9 record
  for (const w of wins.filter((x) => x && Number.isInteger(x.win) && okPairs(x.tabs))) {
    // the 0.12 record kept want / target / area / placed once, for the one AFOS showed (cur); 0.13 per window (CFG-1449)
    const own = "want" in w ? w : w.cur === true ? rec : {};
    const one = { win: w.win, tabs: w.tabs, ...(w.max === true ? { max: true } : {}), ...(w.cur === true ? { cur: true } : {}),
      want: own.want === "shown" ? "shown" : "hidden", target: boxOf(own.target), area: boxOf(own.area), placed: boxOf(own.placed) };
    const r = await findDock(one);
    if (r) takeDock(r.w, r.moved, one);
    else dockPend.push({ w: one, until: Date.now() + RELINK_MS });
  }
  if (dockPend.length) pendT = setTimeout(pendGone, RELINK_MS + 50);
}
function pendGone() {   // CFG-1449: the windows given up on leave the record, and AFOS hears they are no longer awaited
  clearTimeout(pendT); pendT = null;
  const now = Date.now(), live = dockPend.filter((p) => now <= p.until);
  if (live.length !== dockPend.length) { dockPend = live; writeDock(); pushTabs(); }
  if (live.length) pendT = setTimeout(pendGone, Math.max(50, Math.min(...live.map((p) => p.until)) - now + 50));
}
function relinkSoon() {   // a window or tab appeared while a kept link waits for its window
  if (!dockPend.length) return;
  const now = Date.now(), live = dockPend.filter((p) => now <= p.until);
  if (live.length !== dockPend.length) { dockPend = live; writeDock(); pushTabs(); }
  if (!live.length) return;
  clearTimeout(relinkT);
  relinkT = setTimeout(async () => {
    for (const p of [...dockPend]) {
      const r = await findDock(p.w);
      if (r && dockPend.includes(p)) takeDock(r.w, r.moved, p.w);
    }
  }, RELINK_WAIT_MS);
}
chrome.windows.onCreated.addListener(() => { boot.then(relinkSoon); });
async function inDock(tabId, win) {   // a tab of a docked window (of that one, when named)
  try { const t = await chrome.tabs.get(tabId); return docks.has(t.windowId) && (win === undefined || t.windowId === win); } catch { return false; }
}
async function afosSpot(m) {   // the AFOS tab the page spoke from, its zoom and its window → where the slot is on the screen
  const cands = [];
  for (const t of await chrome.tabs.query({ active: true })) {
    if (!docks.has(t.windowId) && isAfosUrl(t.url)) cands.push({ tab: t, win: await chrome.windows.get(t.windowId) });
  }
  const c = DockGeom.pick(cands, m.at);
  if (!c) return null;
  const zoom = await chrome.tabs.getZoom(c.tab.id);
  // m.content: where the page starts in the AFOS window, measured by AFOS's Windows helper for a window of content.width ×
  // content.height; a window of another size since → stale: inferred this once, and AFOS measures again
  const mc = m.content, stale = !!mc && (Math.abs(c.win.width - mc.width) > 2 || Math.abs(c.win.height - mc.height) > 2);
  const at = (slot) => DockGeom.target({ win: c.win, zoom, inner: m.inner, slot, insets: m.insets, content: stale ? null : mc });
  const target = at(m.slot), area = m.area ? at(m.area) : null;   // CFG-1409: AFOS's area between its bars, the same way
  return { target, area, geom: { slot: m.slot, zoom, afos: DockGeom.box(c.win), inner: m.inner, target, ...(m.insets ? { insets: m.insets } : {}),
    ...(mc ? { content: mc } : {}), ...(stale ? { stale: true } : {}) } };
}
// CFG-1409 reopened (the DEV 2026-12-18: "maximizing still doesnt work"): AFOS's page hidden is either AFOS gone — another tab
// in front of its window, its window minimized: its docked windows go — or AFOS only covered by a window: on Windows his
// maximize of a docked window covers the AFOS window, Chrome reports the page hidden, and the docked window must stay (it is
// AFOS's owned window: it goes behind any other window together with AFOS). Gone: no AFOS tab in front of a window not minimized
async function afosAway() {
  for (const t of await chrome.tabs.query({ active: true })) {
    if (docks.has(t.windowId) || !isAfosUrl(t.url)) continue;
    const w = await chrome.windows.get(t.windowId).catch(() => null);
    if (w && w.state !== "minimized") return false;
  }
  return true;
}
async function dockCreate(open, marker, at, more = []) {   // a new docked window, over the slot; on its marker page first where the server says so
  const url = marker ? chrome.runtime.getURL("dock.html#" + encodeURIComponent(marker)) : open || undefined;
  const w = await chrome.windows.create({ type: "normal", ...(url ? { url } : {}), focused: true, ...at });
  docks.set(w.id, dockEntry());
  const tab = w.tabs && w.tabs[0] ? w.tabs[0].id : (await chrome.tabs.query({ windowId: w.id }))[0].id;
  docks.get(w.id).seen = [[tab, urlOf(w.tabs && w.tabs[0])]];
  // CFG-1449: a website reopened where it was — its other tabs behind the one he looked at (the marker page stays in front)
  for (const u of more) { const t = await chrome.tabs.create({ windowId: w.id, url: u, active: false }); opened.add(t.id); }
  return { w, tab };
}
// the one AFOS showed steps aside for another (an AFOS before CFG-1449 — no keep): hidden by AFOS's Windows helper (minimize:
// false — CFG-1389) or else minimized
async function stepAside(id, minimize) {
  if (id === null || !docks.has(id)) return;
  docks.get(id).want = "hidden";
  if (!minimize) return;
  const w = await chrome.windows.get(id).catch(() => null);
  if (w && w.state !== "minimized") await chrome.windows.update(id, { state: "minimized" }).catch(() => {});
}
// m.open: a new website — a window of its own ("" = his new-tab page; m.tabs: its other tabs, CFG-1449); m.win: the website (its
// window) to show, else the one AFOS showed last; m.tab: bring that tab of it to the front; m.area: AFOS's area between its bars
// (CFG-1409); m.keep (CFG-1449): every other window stays as it is — AFOS hides the one of the same place itself; then place it
async function dockShow(m) {
  if (!okGeo(m)) return { ok: false, error: "the slot in CSS pixels, please" };
  if (m.open !== undefined && m.open !== "" && !HTTP.test(m.open)) return { ok: false, error: "an http(s) address, please" };
  if (m.marker !== undefined && !DOCK_MARK.test(m.marker)) return { ok: false, error: "a marker of the server's own, please" };
  if (m.win !== undefined && !Number.isInteger(m.win)) return { ok: false, error: "a window id, please" };
  if (m.tabs !== undefined && !Array.isArray(m.tabs)) return { ok: false, error: "tabs: a list of addresses, please" };
  const more = (m.tabs || []).filter((u) => typeof u === "string" && HTTP.test(u)).slice(0, TABS_MAX);
  const spot = await afosSpot(m);
  if (!spot) return { ok: false, error: "no AFOS tab in front to dock to" };
  const prev = dockWin;
  let w, created = false, tab;
  if (m.open !== undefined) {
    ({ w, tab } = await dockCreate(m.open, m.marker, spot.target, more)); created = true;
  } else {
    w = await theWin(m.win !== undefined ? m.win : dockWin);
    if (!w) return { ok: false, gone: true, error: "the docked window is closed" };
    // CFG-1409 reopened: AFOS never maximizes a docked window — one maximized while shown is his maximize, its look not taken
    // yet (AFOS's page, covered by it for a moment, came back first): taken now, so it goes between the bars, not into the slot
    const dw = docks.get(w.id);
    if (w.state === "maximized" && dw && dw.want === "shown") {
      clearTimeout(snapT.get(w.id)); snapT.delete(w.id);
      dw.snapOff = false; dw.snapAt = [];   // AFOS places it again: its watch starts afresh (as below), this look first
      await dockSnap({ win: w.id });
      w = (await theWin(w.id)) || w;
    }
    if (Number.isInteger(m.tab) && (await inDock(m.tab, w.id))) await chrome.tabs.update(m.tab, { active: true });
    if (w.state !== "normal") w = await chrome.windows.update(w.id, { state: "normal" });
  }
  dockWin = w.id;
  if (prev !== dockWin && m.keep !== true) await stepAside(prev, m.minimize !== false);
  if (tab !== undefined) { opened.add(tab); await save(); }
  const d = docks.get(dockWin);
  d.target = spot.target; d.area = spot.area;
  const goal = place(d);
  const moved = created || DockGeom.RECT.some((k) => w[k] !== goal[k]);   // a new window too: headless puts it elsewhere
  const r = { ok: true, created, window: w.id, ...(tab !== undefined ? { tab } : {}) };
  d.want = "shown"; d.snapOff = false; d.snapAt = [];   // AFOS places it: its watch starts afresh
  pushTabs();
  if (!moved && !spot.geom.stale) { d.placed = DockGeom.box(w); await writeDock(); return r; }   // a stale measurement is told even when nothing moved: AFOS measures again
  if (moved) await chrome.windows.update(w.id, goal);
  const actual = DockGeom.box(await chrome.windows.get(w.id));   // read back: what Chrome did
  d.placed = actual; await writeDock();
  return { ...r, geom: { ...spot.geom, target: goal, actual } };
}
// where a docked window goes: its slot, or — pseudo-maximized (CFG-1409) — AFOS's area between its bars
const place = (d) => (d.max && d.area ? d.area : d.target);
async function dockGo(m) {   // after the owner helper: the site ("" = his new-tab page) loads in the marker page's tab
  if (m.url !== "" && !HTTP.test(m.url || "")) return { ok: false, error: "an http(s) address, please" };
  if (!(await inDock(m.tab))) return { ok: false, error: "not a tab of the docked window" };
  await chrome.tabs.update(m.tab, { url: m.url || NEWTAB });
  return { ok: true };
}
// minimized: chrome.windows refuses bounds that leave a window mostly off the screen (measured). On Windows AFOS's helper hides
// the owned window itself (SW_HIDE — CFG-1389: a minimized window AFOS owns has no taskbar button, so Windows drew its caption
// stub at the bottom left) and says minimize: false — nothing to do here but know it is hidden
// CFG-1449: m.win names the window; none named — AFOS's page went away — every one it shows
async function dockHide(m) {
  if (m && m.win !== undefined && !Number.isInteger(m.win)) return { ok: false, error: "a window id, please" };
  const ids = m && m.win !== undefined ? [m.win] : [...docks].filter(([id, d]) => d.want === "shown" || id === dockWin).map(([id]) => id);
  for (const id of ids) if (docks.has(id)) docks.get(id).want = "hidden";
  await writeDock();
  if (m && m.minimize === false) return { ok: true };
  for (const id of ids) {
    const w = await theWin(id);
    if (w && w.state !== "minimized") await chrome.windows.update(w.id, { state: "minimized" });
  }
  return { ok: true };
}
// ---- CFG-1388 after a browser restart (or an AFOS restart, CFG-1401 part 2): AFOS's Windows helper finds a window by its
// title, so the named docked window (m.win, else the one AFOS shows) shows its marker page for a moment (the same dock.html a
// new window opens on); the server then has it taken away again
async function dockMark(m) {
  if (!DOCK_MARK.test(m.marker || "")) return { ok: false, error: "a marker of the server's own, please" };
  if (m.win !== undefined && !Number.isInteger(m.win)) return { ok: false, error: "a window id, please" };
  const w = await theWin(m.win !== undefined ? m.win : dockWin);
  if (!w) return { ok: false, gone: true, error: "the docked window is closed" };
  const prev = (await chrome.tabs.query({ windowId: w.id, active: true }))[0];
  markPrev = prev ? prev.id : null;
  const t = await chrome.tabs.create({ windowId: w.id, url: chrome.runtime.getURL("dock.html#" + encodeURIComponent(m.marker)), active: true });
  markTab = t.id;
  return { ok: true, tab: t.id };
}
async function dockUnmark(m) {
  if (!Number.isInteger(m.tab) || m.tab !== markTab) return { ok: false, error: "not the marker tab" };
  const prev = markPrev;
  markTab = null; markPrev = null;
  if (Number.isInteger(prev) && (await inDock(prev))) await chrome.tabs.update(prev, { active: true });   // in its own window
  await chrome.tabs.remove(m.tab).catch(() => {});
  pushTabs();
  return { ok: true };
}

// ---- CFG-1399: it stays where AFOS put it ----------------------------------------------------------------------------------
// the DEV: "tabbed chrome windows should not be moveable by the user, nor maximizable or minimizable. but if we cannot prevent that,
// they should be reset to their correct positino in afos either on unexpected changes, or at least on a timer (but not every
// single second, dont forget performance)". What Windows allows to prevent, AFOS's owner helper prevents (tools/dock-owner.ps1);
// the rest is put back, on events and with no timer: a bounds change of the docked window (windows.onBoundsChanged) or a focus
// change (a minimize moves no bounds — measured in Chromium 143: only onFocusChanged fires; the bounds event's `state` is the
// old one) looks once, SNAP_MS after the last of them, at the window as Chrome has it now — in the dock queue, after any
// placement of AFOS's own. While AFOS shows it and it is not in its normal state or not where AFOS's last placement left it,
// it goes back at once, and AFOS hears of it (dock.snap, numbers only). AFOS's own moves end exactly where it read them back,
// so they are never put back. Hidden by AFOS: left alone; so is every docked window AFOS does not show. More than SNAP_MAX
// within SNAP_WINDOW_MS — something keeps moving it: let be until AFOS places it again.
// CFG-1409 (the DEV: "also maximizing (p3) should pseudo maximize the chrome tab (or later also other applications) within afos, so
// that only top and bottom bar remain visible. restoring the window sends it back within the chat widget"): his maximize is no
// longer put back — it toggles: the window fills AFOS's area between its bars (in its normal state: Chrome's own maximize would
// cover them), and the next maximize puts it back into the chat widget (DockGeom.after). A minimize or a move still goes back
// to where AFOS has it, maximized or not. The dock.snap says which way a toggle went (max), and the mirror carries it.
// CFG-1449: every window AFOS shows has a watch of its own and goes back to its own slot.
const SNAP_MS = 150, SNAP_MAX = 5, SNAP_WINDOW_MS = 10000;
const snapT = new Map();
function snapSoon(id) {
  const d = docks.get(id);
  if (!d || d.want !== "shown" || d.snapOff) return;
  clearTimeout(snapT.get(id));
  snapT.set(id, setTimeout(() => { snapT.delete(id); dockOp({ cmd: "dock.snap", win: id }).catch(() => {}); }, SNAP_MS));
}
const snapAll = () => { for (const [id, d] of docks) if (d.want === "shown") snapSoon(id); };
async function dockSnap(m) {
  const id = m && Number.isInteger(m.win) ? m.win : dockWin, d = docks.get(id);
  if (!d || d.want !== "shown" || !d.target || !d.placed || d.snapOff) return { ok: true };
  const w = await theWin(id);
  if (!w || (w.state === "normal" && DockGeom.RECT.every((k) => w[k] === d.placed[k]))) return { ok: true };
  const now = Date.now(), from = DockGeom.box(w);
  d.snapAt = d.snapAt.filter((t) => now - t < SNAP_WINDOW_MS).concat(now);
  if (d.snapAt.length > SNAP_MAX) { d.snapOff = true; tell("dock.snap", { from, state: w.state, gaveUp: true }); return { ok: true }; }
  const next = DockGeom.after({ state: w.state, max: d.max, area: !!d.area });
  d.max = next.max;
  if (w.state !== "normal") await chrome.windows.update(w.id, { state: "normal" });
  await chrome.windows.update(w.id, place(d));
  d.placed = DockGeom.box(await chrome.windows.get(w.id)); await writeDock();
  tell("dock.snap", { from, state: w.state, to: d.placed, ...(next.toggled ? { max: d.max } : {}) });
  if (next.toggled) pushTabs();   // AFOS learns it: its menus over that area make the window step aside
  return { ok: true };
}
if (chrome.windows.onBoundsChanged) chrome.windows.onBoundsChanged.addListener((w) => { boot.then(() => snapSoon(w.id)); });
chrome.windows.onFocusChanged.addListener(() => { boot.then(snapAll); });
async function dockClose(m) {   // a website button's ×: its tabs, and only the docked windows'
  const mine = [];
  for (const id of Array.isArray(m.tabs) ? m.tabs : []) if (Number.isInteger(id) && (await inDock(id))) mine.push(id);
  if (mine.length) await chrome.tabs.remove(mine);
  return { ok: true };
}
// every docked window's tabs now, to AFOS: the website buttons, which one it showed last (current), which is pseudo-maximized,
// which was found again after a browser restart (relinked, and — CFG-1449 — the id it had: was; said once), which it shows
// (shown), and which windows of its record it still waits for after a restart (pending) — a burst of events: one message
function pushTabs() {
  clearTimeout(pushT);
  pushT = setTimeout(async () => {
    const wins = [];
    for (const [id, d] of [...docks]) {
      let all;
      try { all = (await chrome.tabs.query({ windowId: id })).filter((t) => t.id !== markTab); } catch { continue; }   // never the marker page
      if (!docks.has(id)) continue;
      d.seen = all.map((t) => [t.id, urlOf(t)]);   // the kept link follows its tabs (CFG-1388)
      wins.push({ id, tabs: all.map((t) => ({ id: t.id, url: urlOf(t), title: String(t.title || "").slice(0, 200), active: !!t.active })),
        ...(d.max ? { max: true } : {}), ...(d.relinked ? { relinked: true, ...(Number.isInteger(d.was) ? { was: d.was } : {}) } : {}) });
    }
    await writeDock();
    const shown = [...docks].filter(([, d]) => d.want === "shown").map(([id]) => id);
    if (tell("dock.tabs", { windows: wins, current: dockWin !== null && docks.has(dockWin) ? dockWin : null, shown, pending: dockPend.map((p) => p.w.win) })) {
      for (const x of wins) if (x.relinked && docks.has(x.id)) { docks.get(x.id).relinked = false; delete docks.get(x.id).was; }
    }
  }, 50);
}
const isDock = (windowId) => docks.has(windowId);
const adopt = (id) => { opened.add(id); save(); pushTabs(); };   // a tab he opened in it, or dragged into it: AFOS's too
// his close is final: the link goes at once; the kept record a moment later — a browser that quits reports its windows
// closed too, one after another, and a record still there after a restart finds the restored windows again (CFG-1388): so
// for FORGET_MS after a docked window closed nothing is written, then what is left
const FORGET_MS = 2000;
chrome.windows.onRemoved.addListener((id) => {
  if (!docks.has(id)) return;
  undock(id); pushTabs();
  clearTimeout(holdT);
  holdT = setTimeout(() => { holdT = null; writeDock(); }, FORGET_MS);
});
chrome.tabs.onCreated.addListener((t) => { if (isDock(t.windowId)) adopt(t.id); else boot.then(relinkSoon); });
chrome.tabs.onAttached.addListener((id, info) => { if (isDock(info.newWindowId)) adopt(id); });
chrome.tabs.onDetached.addListener((id, info) => { if (isDock(info.oldWindowId)) pushTabs(); });
chrome.tabs.onRemoved.addListener((id, info) => { if (info && isDock(info.windowId) && !info.isWindowClosing) pushTabs(); });
chrome.tabs.onActivated.addListener((info) => { if (isDock(info.windowId)) pushTabs(); });
chrome.tabs.onUpdated.addListener((id, info, tab) => {
  if (isDock(tab.windowId) && (info.title !== undefined || info.url !== undefined || info.status === "complete")) pushTabs();
  else if (info.url !== undefined) boot.then(relinkSoon);
});
async function withTab(id, f) {
  const refused = { ok: false, error: "not an AFOS tab: the hands act only in tabs opened within AFOS" };
  if (!Number.isInteger(id)) return refused;
  let tab;
  try { tab = await chrome.tabs.get(id); } catch { opened.delete(id); forget(id); save(); return { ok: false, error: "that tab is gone" }; }
  return allowed(tab) ? f(tab) : refused;   // judged on the tab's CURRENT address, every time
}
const site = (url) => { try { const u = new URL(url); return u.origin + u.pathname; } catch { return ""; } };
async function listTabs() {
  const out = [];
  for (const t of await chrome.tabs.query({})) {
    if (allowed(t)) out.push({ id: t.id, title: (t.title || "").slice(0, 200), url: site(t.url), active: !!t.active, afos: isAfosUrl(t.url) });
  }
  return out;
}
async function openTab(url) {
  if (!/^https?:\/\/\S+$/.test(url || "")) return { ok: false, error: "an http(s) address, please" };
  const t = await chrome.tabs.create({ url, active: true });
  opened.add(t.id); await save();
  await loaded(t.id);
  return { ok: true, tab: t.id };
}
function loaded(id, ms = 15000) {
  return new Promise((resolve) => {
    const done = () => { chrome.tabs.onUpdated.removeListener(l); clearTimeout(to); resolve(); };
    const l = (tid, info) => { if (tid === id && info.status === "complete") done(); };
    chrome.tabs.onUpdated.addListener(l);
    const to = setTimeout(done, ms);
    chrome.tabs.get(id).then((t) => { if (t.status === "complete") done(); }).catch(done);
  });
}
async function inject(tabId, target, func, args) {   // guard.js first: a no-op where the content script ran, the guard where it did not (N2)
  await chrome.scripting.executeScript({ target: { tabId, ...target }, files: ["guard.js", "page.js"] });
  return chrome.scripting.executeScript({ target: { tabId, ...target }, func, args });
}
// N4 (review 2026-12-07): for a tab AFOS did not open, the tab's address was checked before the injection — a popup bounced
// off the AFOS origin can navigate in between. The page's own answer carries its origin: frame 0 must report an AFOS origin,
// or the result is dropped.
const NOT_AFOS = { ok: false, error: "not an AFOS tab: the hands act only in tabs opened within AFOS" };
const frame0Afos = (tab, res) => opened.has(tab.id) ||
  res.some((r) => r && r.frameId === 0 && r.result && afosOrigins.includes(r.result.origin));
async function readForm(tab) {
  const res = await inject(tab.id, { allFrames: true }, (p) => globalThis[Symbol.for("afos.hands")].read(p), [policy()]);
  if (!frame0Afos(tab, res)) return NOT_AFOS;
  return { ok: true, frames: res.filter((r) => r && r.result).map((r) => ({ frame: r.frameId, ...r.result })) };
}
const stopError = (why, his) => his || why === USER_STOP ? RESUME_ONLY : `stopped: ${why} — release the tab first`;
const stoppedReply = (tabId) => ({ ok: false, error: stopError(stopped.get(tabId), mine.has(tabId)), stopped: true,
  reason: stopped.get(tabId), user: mine.has(tabId) });
async function fillForm(tab, m) {
  if (stopped.has(tab.id)) return stoppedReply(tab.id);
  const who = typeof m.who === "string" && m.who ? m.who.slice(0, 40) : "Coordinator", p = policy();
  takeAt.set(tab.id, Date.now());
  const taken = await inject(tab.id, { allFrames: true }, (a) => globalThis[Symbol.for("afos.hands")].take(a), [{ who, policy: p }]);
  if (!frame0Afos(tab, taken)) { await releaseTab(tab); return NOT_AFOS; }
  if (stopped.has(tab.id)) return stoppedReply(tab.id);   // his Esc, or a frame the page inserted, landed during take
  const frame = Number.isInteger(m.frame) ? m.frame : 0, b = await block(tab.id, originsOf(taken));
  let res, failed = false;
  b.filling = true;
  try {
    res = await inject(tab.id, { frameIds: [frame] }, (a) => globalThis[Symbol.for("afos.hands")].fill(a),
      [{ fields: Array.isArray(m.fields) ? m.fields : [], who, pace: m.pace, policy: p }]);
  } catch (e) { failed = true; }   // the frame went away mid-fill: a submit the page did itself (finding 4)
  await new Promise((r) => setTimeout(r, REPORT_MS));   // what the last field set off answers with this fill; the rules stay
  b.filling = false; b.ended = Date.now();
  if (failed) {
    await markStopped(tab.id, LEFT);
    return stoppedReply(tab.id);
  }
  const r = (res[0] && res[0].result) || { filled: [], kept: [], refused: [], stopped: true, reason: LEFT };
  if (frame === 0 && !frame0Afos(tab, res)) { await releaseTab(tab); return NOT_AFOS; }
  delete r.origin;
  if (r.stopped || stopped.has(tab.id)) {   // also a send blocked, or his input, after the last field; the first reason stands
    await markStopped(tab.id, r.reason || USER_STOP);
    Object.assign(r, { stopped: true, reason: stopped.get(tab.id) });
  }
  return { ok: true, ...r };
}
async function highlight(tab, m) {
  const frame = Number.isInteger(m.frame) ? m.frame : 0;
  if (!opened.has(tab.id)) {   // N4: the tab's current frame 0 must still be AFOS's
    const probe = await inject(tab.id, { frameIds: [0] }, () => ({ origin: location.origin }), []);
    if (!frame0Afos(tab, probe)) return NOT_AFOS;
  }
  const res = await inject(tab.id, { frameIds: [frame] }, (a) => globalThis[Symbol.for("afos.hands")].highlight(a), [{ ref: m.ref, ms: m.ms, policy: policy() }]);
  const r = (res[0] && res[0].result) || { ok: false, error: "no such frame" };
  delete r.origin;
  return r;
}
const hisStop = (tabId) => ({ ok: false, error: RESUME_ONLY, stopped: true, reason: stopped.get(tabId), user: true });
async function releaseTab(tab) {   // the fleet ends the take-over: the bar goes; the rules no sooner than SETTLE_MS after the fill
  if (mine.has(tab.id)) return hisStop(tab.id);   // Q-1328-11: his stop — the page keeps its state, the banner stays
  // the bar goes now; a stopped tab's banner stays up until the stop is really lifted (review LOW 4)
  try { await inject(tab.id, { allFrames: true }, () => globalThis[Symbol.for("afos.hands")].release({ keepBanner: true }), []); } catch {}
  const b = blocks.get(tab.id);
  if (b) {
    const wait = (b.filling || !b.ended ? Date.now() : b.ended) + SETTLE_MS - Date.now();
    if (wait > 0) await new Promise((r) => setTimeout(r, wait));
    if (blocks.get(tab.id) === b) await unblock(tab.id);
  }
  if (mine.has(tab.id)) { await banner(tab.id, true); return hisStop(tab.id); }   // he pressed in the tab meanwhile: his now, banner up
  const was = stopped.has(tab.id);
  stopped.delete(tab.id); stopAt.delete(tab.id); await save();   // after the wait: a send in it is the fleet's fill's, and this release ends it
  if (was) await banner(tab.id, false);
  return { ok: true };
}
function banner(tabId, on) {   // "Fleet stopped here — Resume" in the tab's top frame (page.js, the extension's own UI)
  return inject(tabId, { frameIds: [0] }, (o) => globalThis[Symbol.for("afos.hands")].banner(o), [on]).catch(() => {});
}
function tellStop(tabId) {   // not paired now: the pairing sends every stop (connect)
  tell("stopped", { tab: tabId, reason: stopped.get(tabId), user: mine.has(tabId) });
}
// The first reason stands; every frame's fill learns it; his stays his. A stop already there becomes his only by his press
// (heard: user=true) — never by a USER_STOP that is just a default reason (a fill's answer that names none).
async function markStopped(tabId, reason, user = false) {
  const why = typeof reason === "string" && reason ? reason.slice(0, 120) : USER_STOP;
  if (stopped.has(tabId)) {
    if (user === true && !mine.has(tabId)) { mine.add(tabId); await save(); tellStop(tabId); }
    return;
  }
  stopped.set(tabId, why); stopAt.set(tabId, Date.now());
  if (user || why === USER_STOP) mine.add(tabId);
  await save();
  tellStop(tabId);
  try {
    await chrome.scripting.executeScript({ target: { tabId, allFrames: true }, args: [why],
      func: (w) => { const h = globalThis[Symbol.for("afos.hands")]; return h && h.stop(w); } });
  } catch {}
  await banner(tabId, true);
}
// ---- Q-1328-11: his Resume — the only way a stop of his ends --------------------------------------------------------------
async function resumeTab(tabId) {   // the page lets go (bar, marks, banner, its stop state), the send block goes at once: his turn
  try {
    await chrome.scripting.executeScript({ target: { tabId, allFrames: true },
      func: () => { const h = globalThis[Symbol.for("afos.hands")]; return h && h.release(); } });
  } catch {}
  await unblock(tabId);
  forget(tabId); await save();
}
async function pressed(tabId) {   // a trusted press of his in the tab's top frame since the stop, at most RESUME_MS ago
  const ok = () => { const p = lastPress.get(tabId); return p !== undefined && p > (stopAt.get(tabId) || 0) && Date.now() - p <= RESUME_MS; };
  for (let t0 = Date.now(); !ok() && Date.now() - t0 < PRESS_WAIT_MS;) await new Promise((r) => setTimeout(r, 20));
  return ok();
}
async function pageResume(sender) {   // the banner's Resume (page.js asks only on his trusted press); the worker wants that press too
  const tabId = sender.tab.id;
  if (sender.frameId !== 0) return { ok: false, error: "the banner is the top frame's" };
  if (!stopped.has(tabId)) return { ok: false, error: "this tab is not stopped" };
  if (!(await pressed(tabId))) return { ok: false, error: "no press of his on the banner" };
  await resumeTab(tabId);
  tell("resumed", { tab: tabId });
  return { ok: true };
}
async function afosResume(tabId) {   // his click on the tab's Resume in AFOS, relayed by the server
  if (!Number.isInteger(tabId)) return { ok: false, error: "a tab id, please" };
  const ok = () => !!afosIntent && afosIntent.tab === tabId && afosIntent.at > (stopAt.get(tabId) || 0) && Date.now() - afosIntent.at <= RESUME_MS;
  for (let t0 = Date.now(); !ok() && Date.now() - t0 < PRESS_WAIT_MS;) await new Promise((r) => setTimeout(r, 20));
  if (!ok()) return { ok: false, error: "no press of his on that tab's Resume in AFOS — if AFOS had just come to the front, click Resume once more" };   // review F1: a faked Origin ends here
  afosIntent = null;   // one press, one resume
  if (stopped.has(tabId)) await resumeTab(tabId);   // one the worker forgot (a browser restart) answers ok: the broker's goes
  return { ok: true };
}
chrome.runtime.onMessage.addListener((msg, sender, reply) => {
  if (!msg || !sender.tab) return;
  const done = typeof reply === "function" ? reply : () => {};
  // page.js reports USER_STOP only for his own trusted key or press during the take-over (review F2: his, whatever came first)
  if (msg.type === "stopped") markStopped(sender.tab.id, msg.reason, msg.reason === USER_STOP);
  if (msg.type === "resume") { pageResume(sender).then(done, () => done({ ok: false })); return true; }
  if (msg.type !== "input") return;
  if (sender.frameId === 0 && Number.isFinite(Number(msg.at))) lastPress.set(sender.tab.id, Math.max(lastPress.get(sender.tab.id) || 0, Number(msg.at)));
  if (Number.isInteger(msg.resume) && sender.frameId === 0 && afosPage(sender.url) && Number.isFinite(Number(msg.at))) {
    afosIntent = { tab: msg.resume, at: Number(msg.at) };   // his press on a tab's Resume in AFOS (the server's resume follows)
  }
  heard(sender.tab.id, msg.at).then((lifted) => done({ lifted }), () => done({ lifted: false }));
  return true;   // the answer comes once the rules are gone: until then the guard holds his first Enter or Space
});
