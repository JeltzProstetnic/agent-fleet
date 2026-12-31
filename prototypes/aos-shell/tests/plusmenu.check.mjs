// CFG-1715 (UN-140; the user 2026-12-23, verbatim: "the plus in the browser widget must offer the same items as the plus in the chat
// widgets, meaning probably a full merge/unification of the chat and web widgets") in a real headless Chrome
// (tests/test_plusmenu_chrome.py), on tests/test_qpin_chrome.py's offline test server. A browser widget (pane-1, the docked
// browser's pane) in column c1 and a chat widget (chatw-1, holding waity) in column right:
//   items    — the browser widget's "+" lists exactly the chat widget's "+" items, in the same order
//   website  — the browser widget's "+" › Website opens a website there, as before (the open names its place; it stays a browser widget)
//   session  — the browser widget's "+" › Project session… alpha: the widget is a chat widget now, in the same place, showing alpha's log
//   web      — a chat widget's "+" › Website opens a website tab in that chat widget (the open names its place; it shows its browser slot)
// The docked browser's opens are caught before they reach the server (no Chrome is started). Prints one JSON line.
// Usage: node tests/plusmenu.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-plusmenu-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const get = async (p) => (await fetch(base + p)).json();
const wait = (ms) => page.waitForTimeout(ms);
const until = async (f, ms = 10000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await wait(150); } };
const step = async (name, f) => { try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 400)}`); } };
const opens = [];   // every POST /api/dock op "open" the page sent — answered here, never by the server
await page.route("**/api/dock", async (route) => {
  let body = null;
  try { body = JSON.parse(route.request().postData() || "null"); } catch { body = null; }
  if (body && body.op === "open") { opens.push(body); return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ ok: false, error: "no browser in this test" }) }); }
  return route.continue();
});
const menu = async (root) => {   // his click on that widget's "+": the menu's items, in their order
  await page.click(`${root} .tab-add`);
  await page.waitForSelector("#tabmenu:not([hidden]) [data-kind='website']", { timeout: 5000 });
  return page.$$eval("#tabmenu > *", (xs) => xs.filter((x) => !x.hidden || x.dataset.kind === "office-kinds").map((x) => x.dataset.kind || x.dataset.nyi || x.className));
};
const closeMenu = () => page.evaluate(() => { document.querySelector("#tabmenu").hidden = true; });
const rect = (sel) => page.evaluate((sel) => { const a = document.querySelector(sel); if (!a) return null; const r = a.getBoundingClientRect(); return { left: Math.round(r.left), width: Math.round(r.width) }; }, sel);
const BW = "#desk .area.pane.site[data-w='pane-1']", W1 = ".area.chatw[data-w='chatw-1']";

await post("/api/mosaic", { mode: "columns" });
await post("/api/layout", { cols: ["left", "center", "c1", "right"] });
out.addBrowser = await post("/api/panes", { op: "add", tab: "web:dock", layout: { cols: ["left", "center", "c1", "right"], sides: { "pane:new": "c1" }, order: ["pane:new"] } });
out.addChat = await post("/api/panes", { op: "add", tab: "waity", layout: { cols: ["left", "center", "c1", "right"], sides: { "pane:new": "right" }, order: ["pane:new"] } });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await page.waitForSelector(BW, { timeout: 15000 });
await page.waitForSelector(W1, { timeout: 15000 });
await wait(900);

await step("items: the browser widget's + lists exactly the chat widget's", async () => {
  out.chatwItems = await menu(W1);
  await closeMenu();
  out.browserItems = await menu(BW);
  await closeMenu();
  out.chatItems = await menu(".area.chat");
  await closeMenu();
});
await step("website: the browser widget's + › Website opens a website there, as before", async () => {
  await menu(BW);
  await page.click("#tabmenu [data-kind='website']");
  const o = await until(() => opens.find((b) => b.place === "pane-1"), 8000);
  out.website = { place: o ? o.place : null, blank: o ? o.blank === true : null, stillBrowser: !!(await page.$(BW)), panes: (await get("/api/state")).panes };
});
await step("session: + › Project session… alpha in the browser widget — a chat widget in its place, alpha shown", async () => {
  out.before = await rect(BW);
  out.beforeSide = await page.evaluate(() => S.areas["pane-1"]?.side ?? null);
  await menu(BW);
  await page.fill("#tabmenu input[data-kind='session']", "alpha");
  await page.press("#tabmenu input[data-kind='session']", "Enter");
  const cid = await until(() => page.evaluate(() => Object.keys(S.chatw || {}).find((k) => k !== "chatw-1" && (S.chatw[k].tabs || []).includes("alpha")) || null), 10000);
  out.cid = cid;
  const W2 = `.area.chatw[data-w='${cid}']`;
  out.alphaLog = !!(await until(() => page.$(`${W2} .pane-log[data-tab='alpha']`), 10000));
  await until(() => page.evaluate((sel) => document.activeElement === document.querySelector(sel), `${W2} .pane-in`), 3000);
  out.activeEl = await page.evaluate(() => { const a = document.activeElement; return a ? `${a.tagName}.${a.className}` : null; });
  const st = await get("/api/state");
  out.session = { panes: st.panes, rec: st.chatw[cid] || null, side: st.areas[cid]?.side ?? null, browserGone: !(await page.$(BW)),
    tabs: await page.$$eval(`${W2} .chatw-tabs > .tab[data-tab]`, (xs) => xs.map((x) => `${x.classList.contains("on") ? "*" : ""}${x.dataset.tab}`)),
    hasPlus: !!(await page.$(`${W2} .chatw-tabs .tab-add`)), focused: await page.evaluate((sel) => document.activeElement === document.querySelector(sel), `${W2} .pane-in`),
    asked: await page.evaluate(() => !document.querySelector("#askdup") || document.querySelector("#askdup").hidden) };
  out.after = await rect(W2);
  out.items2 = await menu(W2);
  await closeMenu();
});
await step("web: a chat widget's + › Website opens a website tab in that chat widget", async () => {
  const n = opens.length;
  await menu(W1);
  await page.click("#tabmenu [data-kind='website']");
  const o = await until(() => opens.slice(n).find((b) => b.place === "chatw-1"), 8000);
  out.web = { place: o ? o.place : null, active: await page.evaluate(() => chatwRec("chatw-1").active), slot: !!(await page.$(`${W1} .dockslot`)) };
});
console.log(JSON.stringify(out));
await ctx.close();
