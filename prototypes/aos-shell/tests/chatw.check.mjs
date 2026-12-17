// CFG-1455 (UN-045) in a real headless Chrome (tests/test_chatw_chrome.py), on tests/test_qpin_chrome.py's offline test server
// (the Coordinator cfg-agent-fleet idle; waity and waity2 busy at a question; alpha busy). The user 2026-12-11, verbatim: "strictly
// i dont need a mirror of the coordinator, i need a mirror of the chat widget, so i can have two consoles ore chats of different
// projects side by side"; "it is nice that it supports mirroring the coordinator chat, but this should be an exception with a
// warning: are you sure you want to open \"project xy\" in a second window? it is already open in \"position\", tab nr. x."; "the
// widget type should not be chat (coordinator) but just \"Chat\" and it should be the first in the list"; "coordinator mirroring
// is buggy. questions go to the secondary mirror even when the primary is focused." One run, measured step by step.
// Prints one JSON line. Usage: node tests/chatw.check.mjs <afos-base> <columns|mosaic> [shot-dir]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", shotDir = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-chatw-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors, layout };
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 400)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const state = async () => (await fetch(base + "/api/state")).json();
const wait = (ms) => page.waitForTimeout(ms);
const ready = async () => { await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 }); await wait(900); };
await post("/api/mosaic", { mode: layout });
if (layout === "mosaic") await post("/api/empty", { op: "add" });
else await post("/api/layout", { cols: ["left", "center", "c1", "right"] });   // a fourth column: the read gives it an empty widget
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await ready();
const sent = [];
page.on("request", (r) => { if (r.method() === "POST" && /\/api\/session\/[^/]+\/send$/.test(r.url())) sent.push({ url: r.url().replace(base, ""), body: r.postDataJSON() }); });

const W = ".area.chatw[data-w='chatw-1']";
const widget = () => page.evaluate((W) => {
  const a = document.querySelector(W);
  if (!a) return null;
  const r = a.getBoundingClientRect(), log = a.querySelector(".pane-log");
  return { title: a.querySelector("h2 .ctitle")?.textContent || null, tabs: [...a.querySelectorAll(".chatw-tabs > .tab[data-tab]")].map((t) => t.dataset.tab),
    on: a.querySelector(".chatw-tabs > .tab.on[data-tab]")?.dataset.tab || null, add: !!a.querySelector(".chatw-tabs .tab-add"),
    seg: [...a.querySelectorAll(".chatw-tabs .seg.expert button")].map((b) => b.textContent + (b.classList.contains("on") ? "*" : "")),
    log: log ? log.innerText.slice(0, 200) : null, logTab: log?.dataset.tab || null, console: !!a.querySelector(".pane-log .console"),
    card: !!a.querySelector(".pane-log .qcard"), cardNote: a.querySelector(".pane-log .qelse")?.textContent || null,
    input: !!a.querySelector(".pane-in"), empty: a.querySelector(".chatw-none")?.textContent || null, slot: !!a.querySelector(".dockslot"),
    sites: [...a.querySelectorAll(".chatw-tabs > .site-tab")].map((t) => t.dataset.place), rect: { x: Math.round(r.x), w: Math.round(r.width), h: Math.round(r.height) } };
}, W);
const main = () => page.evaluate(() => ({ active: activeTab, strip: [...document.querySelectorAll(".area.chat .tabs > .tab[data-tab]")].map((t) => t.dataset.tab),
  card: !!document.querySelector("#chat-log .qcard"), cardNote: document.querySelector("#chat-log .qelse")?.textContent || null,
  console: !!document.querySelector("#chat-log .console"), rect: (() => { const r = document.querySelector("#desk .area[data-w='chat']").getBoundingClientRect(); return { x: Math.round(r.x), w: Math.round(r.width) }; })() }));
const dialog = () => page.evaluate(() => { const d = document.querySelector("#askdup"); return d && !d.hidden ? { text: d.querySelector(".dupq")?.textContent || "", yes: !!d.querySelector(".dup-yes"), no: !!d.querySelector(".dup-no") } : null; });
// the marks beside a session tab's name (↻▾, ☾, the ring, the ?) in the widget's row and the chat's, for one tab shown in both (CFG-1494)
const marksOf = (t) => page.evaluate((t) => { const cls = (sel) => [...document.querySelectorAll(`${sel} .tst > *`)].map((n) => n.className);
  return { widget: cls(`.area.chatw .chatw-tabs .tab[data-tab='${t}']`), main: cls(`.area.chat .tabs .tab[data-tab='${t}']`) }; }, t);
async function plusSession(scope, name) {   // the "+" of the widget (scope W) or of the chat (".area.chat"), Project session…, the name, Enter
  await page.click(`${scope} .tab-add`);
  await page.waitForSelector("#tabmenu input[data-kind='session']", { timeout: 5000 });
  await page.fill("#tabmenu input[data-kind='session']", name);
  await page.press("#tabmenu input[data-kind='session']", "Enter");
  await wait(700);
}

// 1. the picker in the empty widget: "Chat" first, named just so
const eid = await page.evaluate(() => S.layout.empty[0] || null);
out.picker = await page.evaluate((eid) => [...document.querySelectorAll(`#desk .area.empty[data-w='${eid}'] .wpick-list > button`)].map((b) => b.textContent), eid);
out.mainBefore = await main();
await page.click(`#desk .area.empty[data-w='${eid}'] .wpick-list > button:first-child`);
await page.waitForSelector(W, { timeout: 10000 }).catch(() => {});
await wait(600);
out.created = { widget: await widget(), main: await main(), stored: (await state()).chatw, empty: (await state()).layout.empty };
// 2. a session that only came by itself into the chat's tab row opens here without a question, and leaves that row
await plusSession(W, "alpha");
await page.waitForSelector(`${W} .pane-log .msg`, { timeout: 10000 }).catch(() => {});
out.alpha = { widget: await widget(), main: await main(), dialog: await dialog() };
// 3. a line from its input box goes to that session, typed in this widget
await page.click(`${W} .pane-in`);
await page.keyboard.type("hello from the second chat");
await page.keyboard.press("Enter");
await wait(1200);
out.sent = sent.filter((s) => s.body.text === "hello from the second chat");
// 4. a second session in the same widget: its own tab; its question card in this widget, not pinned over the chat
await plusSession(W, "waity");
await page.waitForSelector(`${W} .pane-log .qcard`, { timeout: 10000 }).catch(() => {});
out.waity = { widget: await widget(), pinned: await page.evaluate(() => [...document.querySelectorAll("#qpin .qpin-title")].map((t) => t.textContent)) };
// 5. a tab click shows it; a tile of a session open here shows it here — no question, no second copy in the chat
await page.click(`${W} .chatw-tabs > .tab[data-tab='alpha']`);
await wait(500);
out.tabClick = { on: (await widget()).on, focus: await page.evaluate((W) => document.activeElement === document.querySelector(`${W} .pane-in`), W) };
await page.click(`${W} .chatw-tabs > .tab[data-tab='waity']`);
await wait(400);
await page.click(".tile[data-id='project:alpha']");
await wait(700);
out.tile = { widget: await widget(), main: await main(), dialog: await dialog() };
if (shotDir) await page.screenshot({ path: join(shotDir, `cfg1455-two-chats-${layout}.png`) });
// 6. a tab already open in the chat (waity2, opened there by hand): the question, No keeps all as it was, Yes opens it here too
await page.click(".tile[data-id='project:waity2']");
await wait(700);
const mainWaity2 = await main();
await plusSession(W, "waity2");
out.dupNo = { dialog: await dialog(), main: mainWaity2 };
if (shotDir) await page.screenshot({ path: join(shotDir, `cfg1455-question-${layout}.png`) });
await page.click("#askdup .dup-no");
await wait(400);
out.dupNo.after = { widget: await widget(), dialog: await dialog() };
await plusSession(W, "waity2");
await page.click("#askdup .dup-yes");
await wait(800);
out.dupYes = { widget: await widget(), main: await main(), marks: await marksOf("waity2") };   // in both rows now: the same marks beside its name
// 7. Home (the Coordinator) is tab 1 of the chat: the same question names it
await plusSession(W, await page.evaluate(() => S.coordinator));
out.dupHome = await dialog();
await page.click("#askdup .dup-no");
await wait(300);
// 8. the other way round: the chat's "+" for a session open in the widget names the widget, its place and its tab number
await plusSession(".area.chat", "alpha");
out.dupBack = await dialog();
await page.click("#askdup .dup-no");
await wait(300);
// 9. the experimental duplicate: waity2 shown in both, its question card only in the copy he worked in last
await page.click(`${W} .chatw-tabs > .tab[data-tab='waity2']`);
await page.click(".area.chat .tabs > .tab[data-tab='waity2']");
await page.mouse.click(...(await page.evaluate(() => { const r = document.querySelector("#chat-log").getBoundingClientRect(); return [r.x + 20, r.y + 20]; })));
await page.evaluate(async () => { await refreshTab(); await paneFetch("waity2"); });
await wait(600);
out.cardMain = { main: await main(), widget: await widget() };
await page.mouse.click(...(await page.evaluate((W) => { const r = document.querySelector(`${W} .pane-log`).getBoundingClientRect(); return [r.x + 20, r.y + 20]; }, W)));
await page.evaluate(async () => { await refreshTab(); await paneFetch("waity2"); });
await wait(600);
out.cardWidget = { main: await main(), widget: await widget() };
// 10. a reload brings the widget back with its tabs and the one it showed
await page.click(`${W} .chatw-tabs > .tab[data-tab='alpha']`);
await wait(500);
await page.reload({ waitUntil: "domcontentloaded" });
await ready();
await page.waitForSelector(`${W} .pane-log .msg`, { timeout: 10000 }).catch(() => {});
out.reload = { widget: await widget(), main: await main(), stored: (await state()).chatw };
// 11. each chat widget its own chat | console switch (Q-1455-B1 "Switch per widget"): the widget's console leaves the chat as it
// is; kept over a reload; the chat's own switch then makes two consoles side by side, and the chat's chat view again leaves the
// widget's console alone
const mainSeg = () => page.evaluate(() => [...document.querySelectorAll(".area.chat .tabs .seg.expert button")].map((b) => b.textContent + (b.classList.contains("on") ? "*" : "")));
await page.click(`${W} .chatw-tabs .seg.expert button:last-child`);
await page.waitForSelector(`${W} .pane-log .console`, { timeout: 10000 }).catch(() => {});
await wait(1500);
out.ownSwitch = { widget: await widget(), main: await main(), mainSeg: await mainSeg(), stored: (await state()).chatw,
  gears: await page.evaluate((W) => ({ widget: !!document.querySelector(`${W} .chatw-tabs .congear`), main: !!document.querySelector(".area.chat .tabs .congear") }), W) };
await page.reload({ waitUntil: "domcontentloaded" });
await ready();
await page.waitForSelector(`${W} .pane-log .console`, { timeout: 10000 }).catch(() => {});
await wait(600);
out.ownSwitchReload = { widget: await widget(), main: await main(), mainSeg: await mainSeg() };
await page.click(".area.chat .tabs .seg.expert button:last-child");
await page.waitForSelector("#chat-log .console", { timeout: 10000 }).catch(() => {});
await wait(600);
out.consoles = { widget: await widget(), main: await main() };
if (shotDir) await page.screenshot({ path: join(shotDir, `cfg1455-two-consoles-${layout}.png`) });
await page.click(".area.chat .tabs .seg.expert button:first-child");
await wait(1500);
out.mainBackToChat = { widget: await widget(), main: await main() };
// the same session in both (the experimental duplicate): the chat's chat view and the widget's console, each kept through the
// polls (4 s for the widget, the tab's refresh for the chat) — one view never replaces the other
await page.click(`${W} .chatw-tabs > .tab[data-tab='waity2']`);
await page.click(".area.chat .tabs > .tab[data-tab='waity2']");
await page.waitForSelector(`${W} .pane-log[data-tab='waity2'] .console`, { timeout: 10000 }).catch(() => {});
await wait(4500);
await page.evaluate(async () => { await refreshTab(); await paneFetch("waity2"); });
await wait(500);
out.sameTwoViews = { widget: await widget(), main: await main() };
await page.click(`${W} .chatw-tabs > .tab[data-tab='alpha']`);
await page.click(`${W} .chatw-tabs .seg.expert button:first-child`);
await wait(800);
// 12. a website in the widget, as in the chat (the docked browser mocked: no Chrome here) — its button and its slot are the widget's
const desk = await page.evaluate(() => S.desktops?.active || null), tab9 = { id: 9, url: "https://example.org/", title: "Example", active: true };
const docked = [], mirror = { tabs: [], windows: [], current: null, window: false, shown: [], asleep: [], docs: [], stopped: [] };
await page.route("**/api/dock", async (route) => {
  const rq = route.request();
  if (rq.method() === "POST") {
    const b = rq.postDataJSON();
    docked.push({ op: b.op, place: b.place ?? null, blank: b.blank ?? null });
    if (b.op === "open") {
      Object.assign(mirror, { tabs: [tab9], windows: [{ id: 90, tabs: [tab9], max: false, home: { desk, place: b.place }, front: true }], current: 90, window: true });
      return route.fulfill({ json: { ok: true, window: 90, tab: 9 } });
    }
    return route.fulfill({ json: { ok: true } });
  }
  return route.fulfill({ json: mirror });
});
await page.click(`${W} .tab-add`);
await page.click("#tabmenu [data-kind='website']");
await wait(1500);
await page.evaluate(() => dockTabsLoad(true));
await wait(800);
out.website = { posted: docked.filter((d) => d.op === "open"), widget: await widget(), mainSites: await page.evaluate(() => [...document.querySelectorAll(".area.chat .tabs > .site-tab")].length) };
// 13. its ✕ closes like a tab's × (CFG-1494, Q-1494-X "Ask + end, like a tab"): ONE question for its live sessions (alpha, waity,
// waity2); No keeps everything; Yes ends each (the end mocked: never a live session here) and closes the widget with its websites —
// an empty widget keeps the place, the chat stays, no tab goes back into the chat's row
const ended = [];
await page.route("**/api/session/*/end", (route) => { ended.push(decodeURIComponent(route.request().url().replace(base, ""))); route.fulfill({ json: { ok: true, op: "end" } }); });
await page.click(`${W} h2 .tools .chatw-x`);
await wait(500);
out.xAsk = { dialog: await dialog(), widget: await widget() };
await page.click("#askdup .dup-no");
await wait(700);
out.xNo = { dialog: await dialog(), widget: await widget(), ended: [...ended], stored: (await state()).chatw };
await page.click(`${W} h2 .tools .chatw-x`);
await wait(500);
await page.click("#askdup .dup-yes");
await wait(1500);
out.closed = { widget: await widget(), stored: (await state()).chatw, empty: (await state()).layout.empty.length, main: await main(), ended: [...ended], dialog: await dialog() };
console.log(JSON.stringify(out));
await ctx.close();
