// CFG-1449 — docked websites side by side, never moved unless dragged, restored where they were: the REAL afos-hands extension in
// a real Chromium against a throwaway AFOS server (tests/test_dock_chrome.py; its owner helper a fake, a control port that
// restarts the AFOS server on the same port and state). The user, verbatim: "having two or more websites open side by side is
// something every user will expect to work"; "web pages should NOT move between layout elements except if dragged by the user";
// "we need to keep track of which website was opened in which widget, taking into account the possibility of multiple browser
// widgets and multiple chat widgets and on a fresh start we need to reconstruct what was open where it was open"; Q-1449-REMOVE
// "Close them". Every website from a page of the fixture site, so its address tells which one a window is. Steps:
//   side      — a website in the chat (W1), its button dragged with the mouse onto a column: a browser widget P1 with it; a second
//               website in the chat (W2): W1 on P1's slot and W2 on the chat's slot AT THE SAME TIME
//   pane_plus — a third website in P1 (W3): it replaces W1 there (W1 minimized), the chat's W2 stays on the screen
//   second    — W3's button dragged out of P1's header onto another column: a second browser widget P2; P1 shows W1 again — three
//               websites on the screen at once, each on its own slot
//   follow    — the AFOS window made smaller: every window follows its own slot
//   covered   — the chat's "+" menu open over the chat: only W2 steps aside; closed again: W2 is back
//   typed     — a line typed under each place names that place's own page
//   moved     — W1's button dragged from P1 onto the chat's tab row: W1 lives in the chat (shown there, W2 steps aside), P1 shows
//               its launcher; the server's record says so
//   afos      — the AFOS server restarted and the page reloaded: every button where it was, each place's website on its slot
//   browser   — the browser quit and started again (it does not bring the windows back): each place's front website is reopened
//               where it was (its address), the chat's other one has a button that sleeps until clicked
//   removed   — P2's ✕: its website's window closes; nothing is added to the chat
// Env: AOS_DOCK_BASE, AOS_DOCK_PAIRING, AOS_DOCK_A (the fixture site), AOS_DOCK_CONTROL (POST /restart), AOS_DOCK_SHOTS (a
// directory for screenshots, optional). Prints one JSON line; exit 0.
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
const { AOS_DOCK_BASE: base, AOS_DOCK_PAIRING: pairing, AOS_DOCK_A: A, AOS_DOCK_CONTROL: control } = process.env;
const shots = process.env.AOS_DOCK_SHOTS || "";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const errors = [], out = {};
const step = async (name, f) => {   // the steps build on each other: after a failed one the rest is skipped (said in the output)
  if (errors.length) { out.skipped = [...(out.skipped || []), name.split(":")[0]]; return; }
  process.stderr.write(`step: ${name}\n`);
  try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 600)}`); }
};
setTimeout(() => { console.log(JSON.stringify({ ...out, errors: [...errors, "watchdog: the check ran out of time"] })); process.exit(0); }, 285000).unref();
const until = async (f, ms = 10000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await sleep(100); } };

const profile = mkdtempSync(join(tmpdir(), "afos-dock-multi-"));
const launch = () => chromium.launchPersistentContext(profile, {
  executablePath: exe, headless: true, chromiumSandbox: true, viewport: null,
  args: [`--disable-extensions-except=${ext}`, `--load-extension=${ext}`, "--screen-info={0,0 1920x1200}",
    "--window-size=1700,1000", "--window-position=0,0"] });
let ctx = await launch();
let sw = ctx.serviceWorkers()[0] || await ctx.waitForEvent("serviceworker", { timeout: 15000 });
const port = new URL(base).port;
await sw.evaluate((cfg) => chrome.storage.local.set(cfg), { server: `ws://127.0.0.1:${port}/api/hands`, token: pairing });
const paired = () => until(async () => ((await sw.evaluate(() => chrome.storage.local.get("state"))).state || {}).state === "connected", 15000);
out.paired = await paired();

const info = (id) => sw.evaluate(async (id) => { const w = await chrome.windows.get(id, { populate: true });
  return { id: w.id, state: w.state, left: w.left, top: w.top, width: w.width, height: w.height,
    urls: w.tabs.map((t) => t.url || t.pendingUrl || "") }; }, id).catch(() => null);
const docked = () => sw.evaluate(() => [...docks.keys()]);
const box = (w) => w && { left: w.left, top: w.top, width: w.width, height: w.height };
const near = (a, b) => !!a && !!b && ["left", "top", "width", "height"].every((k) => Math.abs(a[k] - b[k]) <= 1);
const api = async () => (await (await fetch(base + "/api/dock")).json());
let page;
const net = [];   // what the page asked of /api/panes and the dock's moves, and what came back — said in the output when a step fails
async function openPage() {
  page = (await ctx.pages())[0] || await ctx.newPage();
  page.on("pageerror", (e) => errors.push("page: " + String(e.message || e).slice(0, 300)));
  page.on("response", async (r) => {
    const q = r.request();
    if (q.method() !== "POST" || !/\/api\/(panes|dock)$/.test(r.url())) return;
    const body = q.postDataJSON() || {};
    if (r.url().endsWith("/api/dock") && !["home", "forget", "close"].includes(body.op)) return;
    net.push({ url: r.url().replace(base, ""), sent: JSON.stringify(body).slice(0, 300), status: r.status(), got: (await r.text().catch(() => "")).slice(0, 200) });
  });
  await page.goto(base + "/", { waitUntil: "domcontentloaded" });
  await page.waitForSelector(".area.chat .tabs", { timeout: 30000 });
}
await openPage();
const coord = await page.evaluate(() => S.coordinator);
const PANE = (k) => `#desk .area.pane[data-w='${k}']`;
const paneKeys = () => page.evaluate(() => dockPaneKeys());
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
const chatSlot = () => onScreen(".area.chat .dockslot");
const paneSlot = (k) => () => onScreen(`${PANE(k)} .dockslot`);
// a docked window shown in that slot: normal, exactly on it (what Chrome reports against what the page measures)
const shownAt = async (id, slot) => until(async () => { const w = await info(id), s = await slot(); return w && w.state === "normal" && near(box(w), s) ? "shown" : null; }, 7000)
  || JSON.stringify({ window: await info(id), slot: await slot() });
const stateOf = async (id, want) => until(async () => { const w = await info(id); return w && w.state === want ? want : null; }, 6000) || (await info(id))?.state || "gone";
const btns = (sel) => page.$$eval(sel, (bs) => bs.map((b) => [Number(b.dataset.dtab || 0) || b.dataset.sleep, b.classList.contains("on")])).catch(() => null);
const chatBtns = () => btns(".area.chat .tabs > .site-tab");
const paneBtns = (k) => btns(`${PANE(k)} .psites .site-tab`);
const idleOf = (sel) => page.evaluate((s) => { const n = document.querySelector(s); return !!n && !n.hidden && !!n.getClientRects().length && !!n.querySelector(".di-add"); }, sel);
async function newWindow(before, ms = 10000) { return until(async () => (await docked()).find((id) => !before.includes(id)) ?? null, ms); }
async function openIn(url, place) {   // a favourite clicked there (the chat's bookmark bar; a widget's launcher)
  const before = await docked();
  await page.evaluate(([u, p]) => openSite(u, p), [url, place]);
  return newWindow(before);
}
const center = (sel) => page.evaluate((s) => { const n = document.querySelector(s); if (!n || !n.getClientRects().length) return null;
  const r = n.getBoundingClientRect(); return { x: r.x + Math.min(12, r.width / 2), y: r.y + r.height / 2 }; }, sel);
const middle = (sel) => page.evaluate((s) => { const n = document.querySelector(s); if (!n || !n.getClientRects().length) return null;
  const r = n.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height * 0.55 }; }, sel);
// the middle of a widget in a column without the chat and without a browser widget (Columns or Mosaic, whichever the desk is in):
// let go there, the website becomes a browser widget of its own in that column
const freeColumn = () => page.evaluate(() => {
  const cols = [...document.querySelectorAll("#mosaic > .mcol[data-col], #desk > .col[data-col]")]
    .filter((c) => !c.hidden && c.getClientRects().length && !c.querySelector(".area.chat") && !c.querySelector(".area.pane[data-tab='web:dock']"));
  for (const c of cols) {
    const a = [...c.querySelectorAll(".area[data-w]")].find((x) => x.getClientRects().length && x.getBoundingClientRect().height > 80);
    if (a) { const r = a.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; }
  }
  return null;
});
async function drag(fromSel, toAt) {   // his mouse: pressed on a button, moved past 6 px, carried to the target, let go
  await page.waitForSelector(fromSel, { timeout: 8000 }).catch(() => {});   // its button comes once the extension reported the window
  const from = await center(fromSel), to = await toAt();
  if (!from || !to) return { error: `no ${!from ? fromSel : "target"}` };
  const pressed = await page.evaluate(([x, y, s]) => { const n = document.elementFromPoint(x, y); return n && n.closest(s) ? null : n?.outerHTML.slice(0, 160) || "nothing"; }, [from.x, from.y, fromSel]);
  if (pressed) {   // what the header holds, measured — where the button went
    const rects = await page.evaluate((s) => { const b = document.querySelector(s), h = b?.closest("h2");
      const r = (n) => { const x = n.getBoundingClientRect(); return [n.className || n.tagName, Math.round(x.left), Math.round(x.width)]; };
      return h ? [r(h), ...[...h.children].map(r), ...[...(h.querySelector(".psites")?.children || [])].map(r)] : null; }, fromSel);
    return { error: "something else lies over the button", pressed: pressed.slice(0, 40), from, rects };
  }
  await page.mouse.move(from.x, from.y); await page.mouse.down();
  await page.mouse.move(from.x + 14, from.y + 10, { steps: 4 });
  await sleep(150);
  await page.mouse.move(to.x, to.y, { steps: 14 });
  await sleep(200);
  const lit = await page.evaluate(([x, y]) => DND.over ? { kind: DND.over.kind, id: DND.over.id || null, col: DND.over.col || null }
    : { none: true, on: DND.on, kind: DND.kind, under: document.elementFromPoint(x, y)?.closest("[data-w], [data-col]")?.outerHTML.slice(0, 120) || null }, [to.x, to.y]);
  await page.mouse.up();
  return lit;
}
const shot = async (name) => { if (shots) await page.screenshot({ path: join(shots, `cfg1449-${name}.png`) }).catch(() => {}); };
const homes = async () => Object.fromEntries((await api()).windows.map((w) => [w.id, [w.home?.place, w.front]]));

let W1, W2, W3, P1, P2;
await step("side: two websites on the screen at once — one in a browser widget, one in the chat", async () => {
  W1 = await openIn(A + "w1", "chat");
  out.w1_first = await shownAt(W1, chatSlot);
  const before = await paneKeys();
  out.mode = await page.evaluate(() => (mosaicMode() ? "mosaic" : "columns"));
  out.drag_out = await drag(`.area.chat .tabs > .site-tab[data-dtab='${W1}']`, freeColumn);
  P1 = await until(async () => (await paneKeys()).find((k) => !before.includes(k)) ?? null, 8000);
  if (!P1) throw new Error(`no browser widget came of the drag (${JSON.stringify(out.drag_out)}; toast: ${await page.$eval("#toast", (t) => t.textContent)})`);
  W2 = await openIn(A + "w2", "chat");
  out.side = { P1, W1, W2, w1: await shownAt(W1, paneSlot(P1)), w2: await shownAt(W2, chatSlot),
    w1_again: await shownAt(W1, paneSlot(P1)), chat: await until(async () => { const b = await chatBtns(); return b && b.length ? b : null; }, 6000) || await chatBtns(),
    pane: await paneBtns(P1), active: await page.evaluate(() => activeTab) };
  await shot("side");
});
await step("pane_plus: a third website in P1 replaces W1 there; the chat's W2 stays", async () => {
  W3 = await openIn(A + "w3", P1);
  out.pane_plus = { W3, w3: await shownAt(W3, paneSlot(P1)), w1: await stateOf(W1, "minimized"), w2: await shownAt(W2, chatSlot),
    pane: await until(async () => { const b = await paneBtns(P1); return b && b.length === 2 ? b : null; }, 4000) || await paneBtns(P1) };
});
await step("second: W3 dragged out of P1 onto the left column — a second browser widget; three websites on the screen", async () => {
  const before = await paneKeys();
  out.drag_second = await drag(`${PANE(P1)} .psites .site-tab[data-dtab='${W3}']`, freeColumn);
  P2 = await until(async () => (await paneKeys()).find((k) => !before.includes(k)) ?? null, 8000);
  if (!P2) throw new Error(`no second browser widget came of the drag (${JSON.stringify(out.drag_second)}; toast: ${await page.$eval("#toast", (t) => t.textContent)})`);
  out.second = { P2, w3: await shownAt(W3, paneSlot(P2)), w1: await shownAt(W1, paneSlot(P1)), w2: await shownAt(W2, chatSlot),
    p1: await paneBtns(P1), p2: await paneBtns(P2), chat: await chatBtns(), homes: await homes() };
  await shot("three");
});
await step("follow: the AFOS window made smaller — every window follows its own slot", async () => {
  await sw.evaluate(async (origin) => { const t = (await chrome.tabs.query({})).find((x) => (x.url || "").startsWith(origin) && !docks.has(x.windowId));
    await chrome.windows.update(t.windowId, { width: 1500, height: 940 }); }, base);
  await sleep(600);
  out.follow = { w1: await shownAt(W1, paneSlot(P1)), w2: await shownAt(W2, chatSlot), w3: await shownAt(W3, paneSlot(P2)) };
});
await step("covered: the chat's + menu over the chat — only W2 steps aside; closed again, W2 is back", async () => {
  await page.click(".area.chat .tab-add");
  out.covered = { w2: await stateOf(W2, "minimized"), w1: (await info(W1))?.state, w3: (await info(W3))?.state };
  await page.keyboard.press("Escape");
  await page.mouse.click(5, 300);
  out.covered.closed = await page.evaluate(() => document.querySelector("#tabmenu")?.hidden !== false);
  out.covered.back = await shownAt(W2, chatSlot);
  out.covered.w1_after = await shownAt(W1, paneSlot(P1));
});
await step("typed: a line under each place names that place's own page", async () => {
  const sent = [];
  await page.route("**/api/chat", async (route) => { sent.push(route.request().postDataJSON()); return route.fulfill({ json: { ok: true, pending: true } }); });
  for (const [sel, text] of [[`${PANE(P2)} .pane-in`, "about w3"], [`${PANE(P1)} .pane-in`, "about w1"], [".area.chat #chat-in", "about w2"]]) {
    await page.fill(sel, text); await page.press(sel, "Enter");
  }
  await until(async () => sent.length >= 3, 5000);
  await page.unroute("**/api/chat");
  const tabOf = (id) => sw.evaluate(async (id) => (await chrome.tabs.query({ windowId: id, active: true }))[0]?.id, id);
  out.typed = { sent: sent.map((b) => [b.text, b.page ? b.page.tab : null]), want: [["about w3", await tabOf(W3)], ["about w1", await tabOf(W1)], ["about w2", await tabOf(W2)]],
    inputs: await page.$$eval("#desk .area.pane .pane-in", (xs) => xs.map((x) => x.value)) };
});
await step("moved: W1's button dragged from P1 onto the chat's tab row — it lives in the chat now", async () => {
  out.drag_back = await drag(`${PANE(P1)} .psites .site-tab[data-dtab='${W1}']`, () => middle(".area.chat .tabs"));
  out.moved = { w1: await shownAt(W1, chatSlot), w2: await stateOf(W2, "minimized"), w3: await shownAt(W3, paneSlot(P2)),
    p1_idle: await until(() => idleOf(`${PANE(P1)} .dockidle`), 5000), p1: await paneBtns(P1),
    chat: await until(async () => { const b = await chatBtns(); return b && b.length === 2 ? b : null; }, 5000) || await chatBtns(), homes: await homes() };
});
await step("afos: the AFOS server restarted, the page reloaded — every button where it was, each place's website on its slot", async () => {
  const r = await fetch(control + "/restart", { method: "POST" });
  out.restart_status = r.status;
  await paired();
  await until(async () => (await api()).windows.length === 3, 15000);
  await page.reload({ waitUntil: "domcontentloaded" });
  await page.waitForSelector(".area.chat .tabs", { timeout: 30000 });
  await until(async () => (await paneKeys()).length === 2, 8000);
  out.afos = { panes: await paneKeys(), homes: await homes(), active: await until(async () => { const a = await page.evaluate(() => activeTab); return a === "web:dock" ? a : null; }, 3000) || await page.evaluate(() => activeTab) };
  if (out.afos.active !== "web:dock") await page.evaluate(() => openTab(Dock.TAB));
  out.afos.w1 = await shownAt(W1, chatSlot); out.afos.w3 = await shownAt(W3, paneSlot(P2)); out.afos.w2 = await stateOf(W2, "minimized");
  out.afos.chat = await chatBtns(); out.afos.p2 = await paneBtns(P2); out.afos.p1_idle = await idleOf(`${PANE(P1)} .dockidle`);
  await shot("after-afos-restart");
});
await step("browser: the browser quit and started again without its windows — each place's front reopened where it was", async () => {
  await sw.evaluate(() => chrome.storage.local.set({ relinkMs: 2500 }));   // a test copy: the extension gives up on its record soon
  await ctx.close();
  await sleep(800);
  ctx = await launch();
  sw = ctx.serviceWorkers()[0] || await ctx.waitForEvent("serviceworker", { timeout: 15000 });
  out.repaired = await paired();
  await openPage();
  await until(async () => (await paneKeys()).length === 2, 8000);
  out.browser = { asleep_first: (await api()).asleep.map((z) => [z.place, z.url.replace(A, ""), z.ready]) };
  await page.evaluate(() => { if (!Dock.isDock(activeTab)) openTab(Dock.TAB); });
  // reopened on their marker pages first (the owner step), then their addresses load
  const reopened = await until(async () => { const v = await api(); return v.windows.length >= 2 && v.windows.every((w) => w.tabs.some((t) => t.url)) ? v.windows : null; }, 25000)
    || (await api()).windows;
  await until(async () => ((await page.$$eval(".area.chat .tabs > .site-tab.asleep", (bs) => bs.length)) === 1), 5000);
  const byUrl = (suffix) => reopened.find((w) => w.tabs.some((t) => t.url === A + suffix));
  const r1 = byUrl("w1"), r3 = byUrl("w3");
  out.browser = { ...out.browser, windows: reopened.map((w) => [w.home?.place, w.tabs.map((t) => t.url.replace(A, ""))]),
    w1: r1 ? await shownAt(r1.id, chatSlot) : "no window for w1", w3: r3 ? await shownAt(r3.id, paneSlot(P2)) : "no window for w3",
    chat: await chatBtns(), asleep: (await api()).asleep.map((z) => [z.place, z.url.replace(A, ""), z.ready]),
    chatSleepers: await page.$$eval(".area.chat .tabs > .site-tab.asleep", (bs) => bs.map((b) => b.dataset.site)) };
  out.browser.r3 = r3 ? r3.id : null;
  await shot("after-browser-restart");
});
await step("removed: P2's ✕ — its website's window closes; nothing is added to the chat", async () => {
  const chatBefore = (await chatBtns()) || [];
  await page.click(`${PANE(P2)} .pback`);
  const r3 = out.browser?.r3;
  out.removed = { gone: r3 ? await until(async () => !(await info(r3)), 6000) : null, panes: await until(async () => { const k = await paneKeys(); return k.length === 1 ? k : null; }, 4000) || await paneKeys(),
    chatBefore: chatBefore.length, chatAfter: ((await chatBtns()) || []).length, mirror: (await api()).windows.map((w) => w.home?.place) };
});
out.coordinator = coord;
out.windows = { W1, W2, W3, P1, P2 };
if (errors.length) out.net = net.slice(-16);
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
