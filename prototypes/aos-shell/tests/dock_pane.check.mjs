// CFG-1440 — the website tabs of the docked browser, with the REAL afos-hands extension in a real Chromium against a throwaway
// AFOS server (the pytest side, tests/test_dock_chrome.py; its owner helper a fake). The user's reports, verbatim: "closing the last
// browser in this tab made the whole tab unusable because it show no favorites and provides no other way to add new chrome
// windows"; "trying to open a new website in THIS (coordinator) tab, opens it in the stranded web browser widget instead ... BUT
// no more browser tabs can be opened in the chat tab, and the browsers in the web widget get no tab buttons so i cannot navigate
// between two sites open there". Here, with real windows and a real close:
//   chat     — "+" › Website from the chat with no pane: a website tab of its own in the chat's tab row
//   pane     — that website's button dragged out onto a column: the browser as a pane, its window placed on the pane's slot
//   from_home — "+" › Website from the Coordinator's tab while the pane is on the desk: a new website in the CHAT, its own button
//               in the chat's tab row, never one more in the pane
//   pane_add — the pane's own "+": a second website in the pane, and a button for each in its header at once (no redraw of the desk)
//   switch   — a button in the pane's header shows its website there, the other steps aside
//   emptied  — both of the pane's windows closed for real: the pane shows the favourites and "+ Website"; a favourite opens there
//   idle_add — emptied again: its "+ Website" opens a new one there
//   api_remove — the pane removed through POST /api/panes (as a session did it): CFG-1449 (Q-1449-REMOVE "Close them") its
//               website closes, nothing goes to the chat; a button of the pane's header holding the focus does not stop the page's look
//   closed   — the chat's website closed: the chat back on Home
// CFG-1449 (the user: "having two or more websites open side by side is something every user will expect to work"): the pane's
// website and the chat's are on the screen at the same time — neither steps aside for the other.
// Env: AOS_DOCK_BASE, AOS_DOCK_PAIRING, AOS_DOCK_A (the fixture site); AOS_DOCK_FAVS: the favourites' addresses, comma-separated;
// AOS_DOCK_EXT: another copy of the extension. Prints one JSON line; exit 0.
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
const { AOS_DOCK_BASE: base, AOS_DOCK_PAIRING: pairing, AOS_DOCK_A: A } = process.env;
const favs = (process.env.AOS_DOCK_FAVS || "").split(",").filter(Boolean);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const errors = [], out = {};
const step = async (name, f) => {
  process.stderr.write(`step: ${name}\n`);
  try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 500)}`); }
};
setTimeout(() => { console.log(JSON.stringify({ ...out, errors: [...errors, "watchdog: the check ran out of time"] })); process.exit(0); }, 270000).unref();
const until = async (f, ms = 10000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await sleep(100); } };

const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-dock-pane-")), {
  executablePath: exe, headless: true, chromiumSandbox: true, viewport: null,
  args: [`--disable-extensions-except=${ext}`, `--load-extension=${ext}`, "--screen-info={0,0 1920x1200}",
    "--window-size=1700,1000", "--window-position=0,0"] });
let sw = ctx.serviceWorkers()[0];
if (!sw) sw = await ctx.waitForEvent("serviceworker", { timeout: 15000 });
const port = new URL(base).port;
await sw.evaluate((cfg) => chrome.storage.local.set(cfg), { server: `ws://127.0.0.1:${port}/api/hands`, token: pairing });
out.paired = await until(async () => ((await sw.evaluate(() => chrome.storage.local.get("state"))).state || {}).state === "connected");

const info = (id) => sw.evaluate(async (id) => { const w = await chrome.windows.get(id, { populate: true });
  return { id: w.id, state: w.state, left: w.left, top: w.top, width: w.width, height: w.height,
    urls: w.tabs.map((t) => t.url || t.pendingUrl || "") }; }, id).catch(() => null);
const docked = () => sw.evaluate(() => [...docks.keys()]);
const box = (w) => w && { left: w.left, top: w.top, width: w.width, height: w.height };
const near = (a, b) => !!a && !!b && ["left", "top", "width", "height"].every((k) => Math.abs(a[k] - b[k]) <= 1);
const api = async () => (await (await fetch(base + "/api/dock")).json());
const serverPanes = async () => (await (await fetch(base + "/api/state")).json()).panes;

const page = (await ctx.pages())[0] || await ctx.newPage();
page.on("pageerror", (e) => errors.push("page: " + String(e.message || e).slice(0, 300)));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs", { timeout: 30000 });
const coord = await page.evaluate(() => S.coordinator);
const PANE = "#desk .area.pane[data-tab='web:dock']";
// where a CSS rect of the page is on the screen, from what Chrome itself reports: the AFOS window's bounds and the AFOS tab's zoom
async function onScreen(sel) {
  const m = await page.evaluate((s) => {
    const n = document.querySelector(s);
    if (!n || !n.getClientRects().length) return null;
    const r = n.getBoundingClientRect();
    return { r: { left: r.left, top: r.top, width: r.width, height: r.height }, inner: { width: innerWidth, height: innerHeight } };
  }, sel);
  if (!m) return null;
  const a = await sw.evaluate(async (origin) => { const t = (await chrome.tabs.query({ active: true })).find((x) => x.url.startsWith(origin) && !docks.has(x.windowId));
    return { win: await chrome.windows.get(t.windowId), zoom: await chrome.tabs.getZoom(t.id) }; }, base);
  const z = a.zoom, side = (a.win.width - m.inner.width * z) / 2, chromeH = a.win.height - m.inner.height * z - side;
  return { left: Math.round(a.win.left + side + m.r.left * z), top: Math.round(a.win.top + chromeH + m.r.top * z),
    width: Math.round(m.r.width * z), height: Math.round(m.r.height * z) };
}
const paneSlot = () => onScreen(`${PANE} .dockslot`);
const chatSlot = () => onScreen(".area.chat .dockslot");
// a docked window shown in that slot: normal, exactly on it (what Chrome reports against what the page measures)
const shownAt = async (id, slot) => until(async () => { const w = await info(id), s = await slot(); return w && w.state === "normal" && near(box(w), s) ? "shown" : null; }, 6000)
  || JSON.stringify({ window: await info(id), slot: await slot() });
const stateOf = async (id, want) => until(async () => { const w = await info(id); return w && w.state === want ? want : null; }, 5000) || (await info(id))?.state || "gone";
const paneBtns = () => page.$$eval(`${PANE} .psites .site-tab`, (bs) => bs.map((b) => [Number(b.dataset.dtab), b.classList.contains("on")])).catch(() => null);
const chatBtns = () => page.$$eval(".area.chat .tabs > .site-tab", (bs) => bs.map((b) => [Number(b.dataset.dtab), b.classList.contains("on")]));
const idleOf = (sel) => page.evaluate((s) => {
  const n = document.querySelector(s);
  if (!n || n.hidden || !n.getClientRects().length) return null;
  return { favs: [...n.querySelectorAll(".di-fav")].map((x) => x.dataset.url), add: !!n.querySelector(".di-add"), text: n.textContent.slice(0, 300) };
}, sel);
const sameIds = (got, want) => JSON.stringify((got || []).map((x) => x[0]).sort()) === JSON.stringify([...want].sort());
// the window a click made: the one docked window that was not there before
async function newWindow(before, ms = 10000) {
  return until(async () => (await docked()).find((id) => !before.includes(id)) ?? null, ms);
}
async function plusFromChat() {   // "+" › Website, as he clicks it in the chat's tab row
  const before = await docked();
  await page.click(".area.chat .tab-add");
  await page.click("#tabmenu button.dm[data-kind='website']");
  return newWindow(before);
}

let W1, W2, W3, W4, W5, paneKey;
await step("chat: + Website with no pane is a website tab of its own in the chat", async () => {
  W1 = await plusFromChat();
  out.chat = { window: W1, buttons: await until(async () => { const b = await chatBtns(); return b.some((x) => x[0] === W1) ? b : null; }, 6000) || await chatBtns(),
    active: await page.evaluate(() => activeTab), at: await shownAt(W1, chatSlot) };
});
await step("pane: its button dragged onto a column — the browser as a pane, its window on the pane's slot", async () => {
  await page.evaluate((w) => paneOut(Dock.TAB, { kind: "row", col: "right", before: null }, w), W1);
  await page.waitForSelector(`${PANE} .dockslot`, { timeout: 10000 });
  paneKey = await page.$eval(PANE, (n) => n.dataset.w);
  out.pane = { key: paneKey, at: await shownAt(W1, paneSlot), paneButtons: await until(async () => { const b = await paneBtns(); return b && b.length ? b : null; }, 4000) || await paneBtns(),
    chatButtons: await chatBtns(), server: await serverPanes() };
});
await step("from_home: + Website from the Coordinator's tab while the pane is there opens in the chat, its own button there", async () => {
  await page.click(`.area.chat .tabs > .tab[data-tab='${coord}']`);
  out.home_pane_at = await shownAt(W1, paneSlot);   // the chat on Home: the pane's website is the one on the screen
  W2 = await plusFromChat();
  out.from_home = { window: W2, active: await until(async () => { const a = await page.evaluate(() => activeTab); return a === "web:dock" ? a : null; }, 5000) || await page.evaluate(() => activeTab),
    chatButtons: await until(async () => { const b = await chatBtns(); return b.some((x) => x[0] === W2 && x[1]) ? b : null; }, 6000) || await chatBtns(),
    paneButtons: await paneBtns(), at: await shownAt(W2, chatSlot), w1: await shownAt(W1, paneSlot),   // CFG-1449: both on the screen
    paneIdle: await idleOf(`${PANE} .dockidle`) };
});
await step("pane_add: the pane's own + — a second website in the pane, a button for each in its header at once", async () => {
  const before = await docked();
  await page.click(`${PANE} .pane-add`);   // CFG-1715: the chat widgets' "+" menu — Website as in the chat
  await page.click("#tabmenu button.dm[data-kind='website']");
  W3 = await newWindow(before);
  out.pane_add = { window: W3, paneButtons: await until(async () => { const b = await paneBtns(); return b && b.length === 2 && b.some((x) => x[0] === W3 && x[1]) ? b : null; }, 3000) || await paneBtns(),
    at: await shownAt(W3, paneSlot), w2: await shownAt(W2, chatSlot), w1: await stateOf(W1, "minimized"), chatButtons: await chatBtns(),
    chatIdle: await idleOf(".area.chat .dockidle"),
    mirror: (await api()).windows.map((w) => [w.id, w.pane === true]), page: await page.evaluate(() => ({ wins: dockWins().map((w) => [w.id, w.pane === true]), paned: dockPaned(), fresh: DOCK.fresh, active: activeTab })) };
  // a line typed under each: the pane's names the page the pane shows; the chat's — its website stepped aside — names none
  const sent = [];
  await page.route("**/api/chat", async (route) => { sent.push(route.request().postDataJSON()); return route.fulfill({ json: { ok: true, pending: true } }); });
  await page.fill(`${PANE} .pane-in`, "fill this form");
  await page.press(`${PANE} .pane-in`, "Enter");
  await page.fill(".area.chat #chat-in", "and what about this");
  await page.press(".area.chat #chat-in", "Enter");
  await until(async () => sent.length >= 2, 4000);
  await page.unroute("**/api/chat");
  out.pane_add.sent = sent.map((b) => [b.text, b.page || null]);
  out.pane_add.w3tab = await sw.evaluate(async (id) => (await chrome.tabs.query({ windowId: id, active: true }))[0]?.id, W3);
  out.pane_add.w2tab = await sw.evaluate(async (id) => (await chrome.tabs.query({ windowId: id, active: true }))[0]?.id, W2);
});
await step("switch: a button in the pane's header shows its website there, the other steps aside", async () => {
  await page.click(`${PANE} .psites .site-tab[data-dtab='${W1}']`);
  out.switch = { at: await shownAt(W1, paneSlot), w3: await stateOf(W3, "minimized"),
    paneButtons: await until(async () => { const b = await paneBtns(); return b && b.some((x) => x[0] === W1 && x[1]) ? b : null; }, 3000) || await paneBtns() };
});
await step("emptied: both of the pane's windows closed for real — favourites and + Website there; a favourite opens in the pane", async () => {
  await sw.evaluate(async ([a, b]) => { await chrome.windows.remove(a); await chrome.windows.remove(b); }, [W1, W3]);
  const idle = await until(() => idleOf(`${PANE} .dockidle`), 8000);
  out.emptied = { idle, pane: !!(await page.$(PANE)), paneButtons: await paneBtns(), w2: await shownAt(W2, chatSlot) };
  const before = await docked();
  await page.click(`${PANE} .dockidle .di-fav[data-url='${favs[0]}']`);
  W4 = await newWindow(before);
  out.fav = { window: W4, url: await until(async () => { const w = await info(W4); return w && w.urls[0] === favs[0] ? w.urls[0] : null; }, 8000) || (await info(W4))?.urls,
    at: await shownAt(W4, paneSlot), paneButtons: await until(async () => { const b = await paneBtns(); return b && b.length === 1 && b[0][0] === W4 ? b : null; }, 4000) || await paneBtns(),
    chatButtons: await chatBtns(), w2: await shownAt(W2, chatSlot) };
});
await step("idle_add: emptied again — its + Website opens a new website there", async () => {
  await sw.evaluate((a) => chrome.windows.remove(a), W4);
  out.idle_again = await until(() => idleOf(`${PANE} .dockidle`), 8000);
  const before = await docked();
  await page.click(`${PANE} .dockidle .di-add`);
  W5 = await newWindow(before);
  out.idle_add = { window: W5, at: await shownAt(W5, paneSlot), paneButtons: await until(async () => { const b = await paneBtns(); return b && b.length === 1 && b[0][0] === W5 ? b : null; }, 4000) || await paneBtns() };
});
await step("api_remove: the pane removed through the API — its website closes (CFG-1449), nothing goes to the chat", async () => {
  await page.focus(`${PANE} .pane-add`);   // a button of the pane's header holds the focus, as after his click on it
  out.look_ok = await page.evaluate(() => deskLookOk());
  const r = await (await fetch(base + "/api/panes", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ op: "remove", id: paneKey }) })).json();
  out.api_remove = { answer: r, server: await serverPanes(), mirror: (await api()).windows.map((w) => w.id) };
  await page.evaluate(() => load(true));   // the 60-s look
  out.after_remove = { pane: !!(await page.$(PANE)), w5gone: await until(async () => !(await info(W5)), 6000),
    chatButtons: await until(async () => { const b = await chatBtns(); return sameIds(b, [W2]) ? b : null; }, 6000) || await chatBtns() };
});
await step("closed: the chat's websites closed — the chat back on Home", async () => {
  await sw.evaluate(async (a) => { await chrome.windows.remove(a); }, W2);
  out.closed = { active: await until(async () => { const a = await page.evaluate(() => activeTab); return a === coord ? a : null; }, 6000) || await page.evaluate(() => activeTab),
    chatButtons: await until(async () => { const b = await chatBtns(); return b.length ? null : b; }, 6000) || await chatBtns(), mirror: (await api()).windows.length };
});
out.coordinator = coord;
out.windows = { W1, W2, W3, W4, W5 };
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
